//! The OEM dust removal (Applied Science Fiction Digital ICE,
//! `oem/DMLDICELib.dll`) under Unicorn; port of `tools/oem_dice.py`.
//!
//! TLB.dll calls it on the 16-bit planar picture before the density LUT:
//! `DMLDICEBegin(0x65, static {0x20, 2, 1, 14, 2, 0, 0, 0})`, then per picture
//! `DMLDICEProcess(handle, dynamic {0x30, planes, d0, d1, 300, negative, 0,
//! 0, 0, d0 - 1, d1 - 1, 0})`. The planes are R, G, B, IR back to back,
//! 14-bit, so the frame goes in as (raw - 300) / 4.
//!
//! The DLL links the MSVC runtime statically and imports only KERNEL32: every
//! import is a stdcall stub, the runtime's DllMain runs first, fs:[0] points
//! at a thread block, and its worker threads run on the spot when
//! WaitForSingleObject waits for them.
//!
//! Only the pixels DICE changes are taken back into the 16-bit frame. One
//! `Dice` per thread (Unicorn is not `Send`); see [`with_thread_dice`].

use std::cell::RefCell;
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::{mpsc, Arc, Mutex};
use std::time::Instant;

use ndarray::{Array2, Array3, ArrayView2, ArrayView3, Axis, Zip};
use unicorn_engine::{Arch, Mode, Prot, RegisterX86, Unicorn};

use crate::emu::{self, arg, fail, set_eax, u32_at, uc_err, Host};
use crate::pe::{align, Pe};

const F_DLLMAIN: u32 = 0x1002_C2C0;
const F_BEGIN: u32 = 0x1002_B640;
const F_PROCESS: u32 = 0x1002_B6F0;
const F_COUNT: u32 = 0x1002_B780;

const STACK_TOP: u32 = 0x0F00_0000;
const STACK_SIZE: u32 = 0x0080_0000;
const TEB: u32 = 0x0F10_0000;
const GDT: u32 = 0x0F11_0000;
const STUB_BASE: u32 = 0x0E00_0000;
const STUB_SPAN: u32 = 0x0080_0000;
const HEAP_BASE: u32 = 0x2000_0000;
const HEAP_SIZE: u32 = 0x6000_0000; // 1.5 GB, committed lazily
const RET_MAGIC: u32 = 0x0E7F_FFF0;
/// Where a thread function run by a wait returns.
const THREAD_RET: u32 = 0x0E7F_FF00;

/// stdcall argument counts of the KERNEL32 imports.
fn stdcall_args(name: &str) -> u16 {
    match name {
        "CreateThread" => 6,
        "WaitForSingleObject" | "SetThreadPriority" | "SetPriorityClass" | "TlsSetValue" | "TerminateProcess" | "GetCPInfo" | "IsBadWritePtr"
        | "IsBadReadPtr" | "SetStdHandle" | "GetProcAddress" => 2,
        "RtlUnwind" | "HeapReAlloc" | "VirtualAlloc" | "SetFilePointer" | "RaiseException" | "GetStringTypeW" => 4,
        "VirtualFree" | "HeapFree" | "HeapAlloc" | "GetModuleFileNameA" | "HeapCreate" => 3,
        "GetModuleHandleA" | "TlsFree" | "SetLastError" | "TlsGetValue" | "EnterCriticalSection"
        | "LeaveCriticalSection" | "ExitProcess" | "SetHandleCount" | "GetStdHandle" | "GetFileType"
        | "GetStartupInfoA" | "DeleteCriticalSection" | "FreeEnvironmentStringsA" | "FreeEnvironmentStringsW"
        | "HeapDestroy" | "InitializeCriticalSection" | "InterlockedDecrement" | "InterlockedIncrement"
        | "SetUnhandledExceptionFilter" | "IsBadCodePtr" | "LoadLibraryA" | "FlushFileBuffers" | "CloseHandle" => 1,
        "WideCharToMultiByte" => 8,
        "WriteFile" | "GetStringTypeA" => 5,
        "MultiByteToWideChar" | "LCMapStringA" | "LCMapStringW" => 6,
        _ => 0,
    }
}

/// `oem/DMLDICELib.dll` under the repo, or `PAKON_DICE_DLL`.
pub fn default_dll(repo: &Path) -> PathBuf {
    std::env::var_os("PAKON_DICE_DLL").map(PathBuf::from).unwrap_or_else(|| repo.join("oem").join("DMLDICELib.dll"))
}

#[derive(Clone, Copy)]
enum Stub {
    HeapAlloc,
    HeapReAlloc,
    HeapFree,
    VirtualAlloc,
    VirtualFree,
    HeapCreate,
    CloseHandle,
    Ret1,
    Ret0,
    GetVersion,
    GetCommandLineA,
    GetModuleFileNameA,
    GetEnvironmentStrings,
    GetStartupInfoA,
    GetStdHandle,
    GetFileType,
    GetCPInfo,
    GetAcp,
    GetTickCount,
    GetCurrentThreadIdOrTlsAlloc,
    GetCurrentProcess,
    TlsSetValue,
    TlsGetValue,
    InterlockedIncrement,
    InterlockedDecrement,
    WriteFile,
    CreateThread,
    WaitForSingleObject,
    Unhandled(usize),
}

impl Stub {
    fn from_name(name: &str) -> Option<Stub> {
        Some(match name {
            "HeapAlloc" => Stub::HeapAlloc,
            "HeapReAlloc" => Stub::HeapReAlloc,
            "HeapFree" => Stub::HeapFree,
            "VirtualAlloc" => Stub::VirtualAlloc,
            "VirtualFree" => Stub::VirtualFree,
            "HeapCreate" => Stub::HeapCreate,
            "CloseHandle" => Stub::CloseHandle,
            "HeapDestroy" | "SetHandleCount" | "SetStdHandle" | "FlushFileBuffers" | "SetThreadPriority"
            | "SetPriorityClass" | "TlsFree" => Stub::Ret1,
            "GetVersion" => Stub::GetVersion,
            "GetCommandLineA" => Stub::GetCommandLineA,
            "GetModuleFileNameA" => Stub::GetModuleFileNameA,
            "GetModuleHandleA" | "LoadLibraryA" | "GetProcAddress" | "GetEnvironmentStringsW" | "GetStringTypeA"
            | "GetStringTypeW" | "LCMapStringA" | "LCMapStringW" | "SetUnhandledExceptionFilter" | "IsBadWritePtr"
            | "IsBadReadPtr" | "IsBadCodePtr" | "GetLastError" | "SetLastError" | "FreeEnvironmentStringsA"
            | "FreeEnvironmentStringsW" | "InitializeCriticalSection" | "EnterCriticalSection" | "LeaveCriticalSection"
            | "DeleteCriticalSection" | "MultiByteToWideChar" | "WideCharToMultiByte" => Stub::Ret0,
            "GetEnvironmentStrings" => Stub::GetEnvironmentStrings,
            "GetStartupInfoA" => Stub::GetStartupInfoA,
            "GetStdHandle" => Stub::GetStdHandle,
            "GetFileType" => Stub::GetFileType,
            "GetCPInfo" => Stub::GetCPInfo,
            "GetACP" | "GetOEMCP" => Stub::GetAcp,
            "GetTickCount" => Stub::GetTickCount,
            "GetCurrentThreadId" | "TlsAlloc" => Stub::GetCurrentThreadIdOrTlsAlloc,
            "GetCurrentProcess" => Stub::GetCurrentProcess,
            "TlsSetValue" => Stub::TlsSetValue,
            "TlsGetValue" => Stub::TlsGetValue,
            "InterlockedIncrement" => Stub::InterlockedIncrement,
            "InterlockedDecrement" => Stub::InterlockedDecrement,
            "WriteFile" => Stub::WriteFile,
            "CreateThread" => Stub::CreateThread,
            "WaitForSingleObject" => Stub::WaitForSingleObject,
            _ => return None,
        })
    }
}

#[derive(Default)]
struct State {
    /// Indexed by `(addr - STUB_BASE) >> 4`.
    stubs: Vec<Stub>,
    unhandled_names: Vec<String>,
    heap: u32,
    sizes: HashMap<u32, u32>,
    free_lists: HashMap<u32, Vec<u32>>,
    tls: HashMap<u32, u32>,
    /// handle -> (proc, param, ran)
    threads: HashMap<u32, (u32, u32, bool)>,
    next_thread: u32,
    /// ESP at each wait running a thread
    waits: Vec<u32>,
    wait_stub: u32,
    strings: u32,
    out: String,
    fault: Option<String>,
    t0: Option<Instant>,
}

impl Host for State {
    fn fault(&mut self) -> &mut Option<String> {
        &mut self.fault
    }
}

type Uc = Unicorn<'static, State>;

fn gdt_entry(base: u32, limit: u32, access: u8, flags: u8) -> [u8; 8] {
    let (base, limit) = (base as u64, limit as u64);
    let v = (limit & 0xFFFF)
        | (base & 0xFF_FFFF) << 16
        | (access as u64) << 40
        | ((limit >> 16) & 0xF) << 48
        | ((flags as u64) & 0xF) << 52
        | ((base >> 24) & 0xFF) << 56;
    v.to_le_bytes()
}

enum Init<'a> {
    Uninit,
    Zero,
    Data(&'a [u8]),
}

fn alloc_aligned(uc: &mut Unicorn<State>, n: u32, min_align: u64, init: Init<'_>) -> Result<u32, String> {
    let size_align = min_align.max(16);
    let aligned = align((n as u64).max(1), size_align);
    if aligned > HEAP_SIZE as u64 {
        return Err("emulated heap exhausted".into());
    }
    let n = aligned as u32;
    if let Init::Data(d) = init {
        if d.len() > n as usize {
            return Err("emulated allocation data exceeds size".into());
        }
    }
    let (p, from_free, new_heap) = {
        let st = uc.get_data_mut();
        let reused = st.free_lists.get_mut(&n).and_then(|list| {
            if min_align <= 16 {
                list.pop()
            } else {
                list.iter().rposition(|&p| (p as u64) & (min_align - 1) == 0).map(|idx| list.swap_remove(idx))
            }
        });
        match reused {
            Some(p) => (p, true, st.heap),
            None => {
                let p64 = align(st.heap as u64, min_align);
                let next = p64.checked_add(n as u64).ok_or_else(|| "emulated heap exhausted".to_string())?;
                if next > HEAP_BASE as u64 + HEAP_SIZE as u64 {
                    return Err("emulated heap exhausted".into());
                }
                (p64 as u32, false, next as u32)
            }
        }
    };
    let write_res = match init {
        Init::Data(d) => uc.mem_write(p as u64, d),
        Init::Zero => uc.mem_write(p as u64, &vec![0u8; n as usize]),
        Init::Uninit => Ok(()),
    };
    if let Err(e) = write_res {
        if from_free {
            uc.get_data_mut().free_lists.entry(n).or_default().push(p);
        }
        return Err(uc_err(e));
    }
    let st = uc.get_data_mut();
    if !from_free {
        st.heap = new_heap;
    }
    st.sizes.insert(p, n);
    Ok(p)
}

fn alloc(uc: &mut Unicorn<State>, n: u32, data: Option<&[u8]>) -> Result<u32, String> {
    let init = match data {
        Some(d) => Init::Data(d),
        None => Init::Zero,
    };
    alloc_aligned(uc, n, 16, init)
}

fn free(uc: &mut Unicorn<State>, p: u32) {
    let st = uc.get_data_mut();
    if let Some(n) = st.sizes.remove(&p) {
        st.free_lists.entry(n).or_default().push(p);
    }
}

/// One KERNEL32 call (or a thread coming back to its wait).
fn stub(uc: &mut Unicorn<State>, addr: u32) {
    if addr == THREAD_RET {
        let st = uc.get_data_mut();
        let (esp, eip) = (st.waits.pop().unwrap_or(0), st.wait_stub);
        let _ = uc.reg_write(RegisterX86::ESP, esp as u64);
        let _ = uc.reg_write(RegisterX86::EIP, eip as u64);
        return;
    }
    let Some(offset) = addr.checked_sub(STUB_BASE).filter(|d| d & 0xF == 0) else { return };
    let Some(kind) = uc.get_data().stubs.get((offset >> 4) as usize).copied() else { return };
    let a = |uc: &Unicorn<State>, i| arg(uc, i);
    let w = |uc: &mut Unicorn<State>, p: u32, b: &[u8]| {
        let _ = uc.mem_write(p as u64, b);
    };
    let r: u32 = match kind {
        Stub::HeapAlloc => {
            let init = if (a(uc, 1) & 0x8) != 0 { Init::Zero } else { Init::Uninit };
            match alloc_aligned(uc, a(uc, 2), 16, init) {
                Ok(p) => p,
                Err(e) => return fail(uc, e),
            }
        }
        Stub::HeapReAlloc => {
            let (flags, old, n) = (a(uc, 1), a(uc, 2), a(uc, 3));
            let init = if (flags & 0x8) != 0 { Init::Zero } else { Init::Uninit };
            let r = match alloc_aligned(uc, n, 16, init) {
                Ok(p) => p,
                Err(e) => return fail(uc, e),
            };
            let keep = n.min(uc.get_data().sizes.get(&old).copied().unwrap_or(0));
            if keep > 0 {
                let b = emu::read(uc, old, keep as usize);
                w(uc, r, &b);
            }
            free(uc, old);
            r
        }
        Stub::HeapFree => {
            free(uc, a(uc, 2));
            1
        }
        Stub::VirtualAlloc => {
            if a(uc, 0) != 0 {
                a(uc, 0)
            } else {
                let sz = align((a(uc, 1) as u64).max(1), 0x1000);
                let Ok(sz32) = u32::try_from(sz) else {
                    return fail(uc, "emulated heap exhausted".into());
                };
                match alloc_aligned(uc, sz32, 0x1000, Init::Zero) {
                    Ok(p) => p,
                    Err(e) => return fail(uc, e),
                }
            }
        }
        Stub::VirtualFree => {
            if a(uc, 2) == 0x8000 {
                free(uc, a(uc, 0)); // MEM_RELEASE
            }
            1
        }
        Stub::HeapCreate => 0x00AB_0000,
        Stub::CloseHandle => {
            let h = a(uc, 0);
            uc.get_data_mut().threads.remove(&h);
            1
        }
        Stub::Ret1 => 1,
        Stub::GetVersion => 0x0A28_0105, // Windows XP
        Stub::GetCommandLineA => uc.get_data().strings,
        Stub::GetModuleFileNameA => {
            let s = b"C:\\DMLDICELib.dll\0";
            let n = (a(uc, 2) as usize).min(s.len());
            let p = a(uc, 1);
            w(uc, p, &s[..n]);
            (n as u32).wrapping_sub(1)
        }
        Stub::Ret0 => 0,
        Stub::GetEnvironmentStrings => uc.get_data().strings + 5, // "\0\0"
        Stub::GetStartupInfoA => {
            let mut b = [0u8; 68];
            b[0] = 68;
            let p = a(uc, 0);
            w(uc, p, &b);
            0
        }
        Stub::GetStdHandle => match a(uc, 0) {
            0xFFFF_FFF6 => 3,
            0xFFFF_FFF5 => 7,
            0xFFFF_FFF4 => 11,
            _ => 0xFFFF_FFFF,
        },
        Stub::GetFileType => 2, // FILE_TYPE_CHAR
        Stub::GetCPInfo => {
            let mut b = [0u8; 18];
            b[0] = 1;
            b[4] = b'?';
            let p = a(uc, 1);
            w(uc, p, &b);
            1
        }
        Stub::GetAcp => 1252,
        Stub::GetTickCount => {
            let st = uc.get_data_mut();
            st.t0.get_or_insert_with(Instant::now).elapsed().as_millis() as u32
        }
        Stub::GetCurrentThreadIdOrTlsAlloc => 1,
        Stub::GetCurrentProcess => 0xFFFF_FFFF,
        Stub::TlsSetValue => {
            let (k, v) = (a(uc, 0), a(uc, 1));
            uc.get_data_mut().tls.insert(k, v);
            1
        }
        Stub::TlsGetValue => {
            let k = a(uc, 0);
            uc.get_data().tls.get(&k).copied().unwrap_or(0)
        }
        Stub::InterlockedIncrement | Stub::InterlockedDecrement => {
            let p = a(uc, 0);
            let cur = u32_at(uc, p);
            let r = if matches!(kind, Stub::InterlockedIncrement) {
                cur.wrapping_add(1)
            } else {
                cur.wrapping_sub(1)
            };
            w(uc, p, &r.to_le_bytes());
            r
        }
        Stub::WriteFile => {
            let (p, n, done) = (a(uc, 1), a(uc, 2), a(uc, 3));
            let s: String = emu::read(uc, p, n as usize).iter().map(|&b| b as char).collect();
            uc.get_data_mut().out.push_str(&s);
            if done != 0 {
                w(uc, done, &n.to_le_bytes());
            }
            1
        }
        Stub::CreateThread => {
            let (proc_, param, id) = (a(uc, 2), a(uc, 3), a(uc, 5));
            let st = uc.get_data_mut();
            let seq = st.next_thread;
            st.next_thread = st.next_thread.wrapping_add(1);
            let h = 0x7000 + 4 * seq;
            st.threads.insert(h, (proc_, param, false));
            if id != 0 {
                w(uc, id, &h.to_le_bytes());
            }
            h
        }
        Stub::WaitForSingleObject => {
            let h = a(uc, 0);
            if let Some(t) = uc.get_data_mut().threads.get_mut(&h).filter(|t| !t.2) {
                // run the thread now: proc(param), returning to THREAD_RET
                t.2 = true;
                let (proc_, param) = (t.0, t.1);
                let sp = emu::esp(uc);
                uc.get_data_mut().waits.push(sp);
                let sp = sp - 0x100 - 8;
                let mut f = THREAD_RET.to_le_bytes().to_vec();
                f.extend_from_slice(&param.to_le_bytes());
                w(uc, sp, &f);
                let _ = uc.reg_write(RegisterX86::ESP, sp as u64);
                let _ = uc.reg_write(RegisterX86::EIP, proc_ as u64);
                return;
            }
            0 // WAIT_OBJECT_0
        }
        Stub::Unhandled(idx) => {
            let name = uc.get_data().unhandled_names[idx].clone();
            return fail(uc, format!("DMLDICELib called an unhandled import: {name}"));
        }
    };
    set_eax(uc, r);
}

/// DMLDICELib.dll in a 32-bit Unicorn machine, Begin'd once.
pub struct Dice {
    uc: Uc,
    handle: u32,
}

/// Defect counts DMLDICEDefectCount reports.
pub type Counts = (u32, u32);

struct ProcessGuard<'a> {
    dice: &'a mut Dice,
    buf: u32,
    counts: u32,
}

impl Drop for ProcessGuard<'_> {
    fn drop(&mut self) {
        if self.counts != 0 {
            free(&mut self.dice.uc, self.counts);
        }
        if self.buf != 0 {
            free(&mut self.dice.uc, self.buf);
        }
    }
}

impl Dice {
    pub fn new(dll: &Path) -> Result<Dice, String> {
        let pe = Pe::read(dll)?;
        let mut uc: Uc = Unicorn::new_with_data(Arch::X86, Mode::MODE_32, State::default()).map_err(uc_err)?;
        emu::map_image(&mut uc, &pe)?;
        let map = |uc: &mut Uc, a: u32, n: u32| uc.mem_map(a as u64, n as u64, Prot::ALL).map_err(uc_err);
        map(&mut uc, STACK_TOP - STACK_SIZE, STACK_SIZE)?;
        map(&mut uc, TEB, 0x20000)?;
        map(&mut uc, HEAP_BASE, HEAP_SIZE)?;
        map(&mut uc, STUB_BASE, STUB_SPAN)?;
        // fs -> the thread block: an exception list end, stack range, self
        let teb: Vec<u8> =
            [0xFFFF_FFFF, STACK_TOP, STACK_TOP - STACK_SIZE, 0, 0, 0, TEB].iter().flat_map(|v: &u32| v.to_le_bytes()).collect();
        uc.mem_write(TEB as u64, &teb).map_err(uc_err)?;
        // flat 32-bit code (1) and data (2), and the thread block (3); with a
        // GDT loaded, SS must be a 32-bit segment or pushes wrap at 64 KB
        uc.mem_write((GDT + 8) as u64, &gdt_entry(0, 0xFFFFF, 0x9A, 0xC)).map_err(uc_err)?;
        uc.mem_write((GDT + 16) as u64, &gdt_entry(0, 0xFFFFF, 0x92, 0xC)).map_err(uc_err)?;
        uc.mem_write((GDT + 24) as u64, &gdt_entry(TEB, 0xFFF, 0x92, 0x4)).map_err(uc_err)?;
        // uc_x86_mmr {u16 selector; u64 base; u32 limit; u32 flags}
        let mut mmr = [0u8; 24];
        mmr[8..16].copy_from_slice(&(GDT as u64).to_le_bytes());
        mmr[16..20].copy_from_slice(&(4 * 8 - 1u32).to_le_bytes());
        uc.reg_write_long(RegisterX86::GDTR, &mmr).map_err(uc_err)?;
        for r in [RegisterX86::SS, RegisterX86::DS, RegisterX86::ES] {
            uc.reg_write(r, 2 << 3).map_err(uc_err)?;
        }
        uc.reg_write(RegisterX86::FS, 3 << 3).map_err(uc_err)?;

        let _ = emu::bind_imports(&mut uc, &pe, STUB_BASE, |name| {
            let k = 4 * stdcall_args(name);
            vec![0xC2, k as u8, (k >> 8) as u8] // ret 4k
        })?;
        let mut stub_table = Vec::with_capacity(pe.imports.len());
        let mut unhandled_names = Vec::new();
        let mut wait_stub = 0u32;
        for (n, (name, _)) in pe.imports.iter().enumerate() {
            if name == "WaitForSingleObject" {
                wait_stub = STUB_BASE + 0x10 * n as u32;
            }
            let kind = match Stub::from_name(name) {
                Some(k) => k,
                None => {
                    unhandled_names.push(name.clone());
                    Stub::Unhandled(unhandled_names.len() - 1)
                }
            };
            stub_table.push(kind);
        }
        {
            let st = uc.get_data_mut();
            st.stubs = stub_table;
            st.unhandled_names = unhandled_names;
            st.wait_stub = wait_stub;
            st.heap = HEAP_BASE;
        }
        let mut s = b"dice\0\0\0C:\\DMLDICELib.dll\0".to_vec();
        s.resize(0x100, 0);
        let strings = alloc(&mut uc, 0x100, Some(&s))?;
        uc.get_data_mut().strings = strings;
        uc.mem_write(RET_MAGIC as u64, &[0xF4]).map_err(uc_err)?; // hlt
        uc.add_code_hook(STUB_BASE as u64, (STUB_BASE + STUB_SPAN - 1) as u64, |uc, addr, _| stub(uc, addr as u32))
            .map_err(uc_err)?;

        let mut d = Dice { uc, handle: 0 };
        if d.call(F_DLLMAIN, &[pe.image_base, 1, 0])? == 0 {
            return Err("DMLDICELib DllMain failed".into());
        }
        d.handle = d.call(F_BEGIN, &[0x65, 0x20, 2, 1, 0xE, 2, 0, 0, 0])?;
        if d.handle == 0 {
            return Err("DMLDICEBegin returned NULL".into());
        }
        Ok(d)
    }

    fn call(&mut self, func: u32, args: &[u32]) -> Result<u32, String> {
        emu::call(&mut self.uc, func, args, STACK_TOP, RET_MAGIC)
    }

    /// Text the DLL wrote to its standard handles during the last picture.
    pub fn output(&self) -> &str {
        &self.uc.get_data().out
    }

    /// rgb14 (H, W, 3), ir14 (H, W): 14-bit. Returns the cleaned rgb14 and
    /// the defect counts.
    pub fn process(&mut self, rgb14: ArrayView3<u16>, ir14: ArrayView2<u16>, negative: bool) -> Result<(Array3<u16>, Counts), String> {
        let (h, w) = ir14.dim();
        if w == 0 || h == 0 || rgb14.dim() != (h, w, 3) {
            return Err(format!("dice::process: expected rgb14 ({h}, {w}, 3) with w, h > 0, got {:?}", rgb14.dim()));
        }
        let plane = w.checked_mul(h).ok_or_else(|| "dice::process: image dimensions overflow".to_string())?;
        let n_bytes = plane.checked_mul(8).ok_or_else(|| "dice::process: buffer size overflow".to_string())?;
        let n = u32::try_from(n_bytes).map_err(|_| "dice::process: buffer exceeds 32-bit address space".to_string())?;
        let mut planes = Vec::with_capacity(n_bytes);
        for c in 0..3 {
            for v in rgb14.index_axis(Axis(2), c).iter() {
                planes.extend_from_slice(&v.to_le_bytes());
            }
        }
        for v in ir14.iter() {
            planes.extend_from_slice(&v.to_le_bytes());
        }
        let buf = alloc(&mut self.uc, n, Some(&planes))?;
        drop(planes);
        let mut g = ProcessGuard { dice: self, buf, counts: 0 };
        let (d0, d1) = (w as u32, h as u32);
        let dynamic = [0x30, g.buf, d0, d1, 300, negative as u32, 0, 0, 0, d0 - 1, d1 - 1, 0];
        {
            let st = g.dice.uc.get_data_mut();
            st.out.clear();
            st.waits.clear();
            st.threads.clear();
        }
        let mut args = vec![g.dice.handle];
        args.extend_from_slice(&dynamic);
        let rc = g.dice.call(F_PROCESS, &args)?;
        if rc != 0 {
            return Err(format!("DMLDICEProcess returned {}", rc as i32));
        }
        g.counts = alloc(&mut g.dice.uc, 8, None)?;
        args.extend_from_slice(&[g.counts, g.counts + 4]);
        g.dice.call(F_COUNT, &args)?;
        let n_counts = (u32_at(&g.dice.uc, g.counts), u32_at(&g.dice.uc, g.counts + 4));
        let raw = g.dice.uc.mem_read_as_vec(g.buf as u64, 6 * plane).map_err(uc_err)?;
        drop(g);
        let out = Array3::from_shape_fn((h, w, 3), |(y, x, c)| {
            let i = 2 * (c * plane + y * w + x);
            u16::from_le_bytes([raw[i], raw[i + 1]])
        });
        Ok((out, n_counts))
    }
}

/// 16-bit samples (black at 300) -> the 14-bit values TLB hands DICE.
pub fn to14(v: u16) -> u16 {
    ((v as f32 - 300.0) / 4.0).clamp(0.0, 16383.0) as u16
}

pub fn from14(v: u16) -> u16 {
    (v as f32 * 4.0 + 300.0 + 0.5).clamp(0.0, 65535.0) as u16
}

fn rebuild_cleaned(raw: ArrayView3<u16>, out14: &Array3<u16>, mask: &Array2<bool>) -> Array3<u16> {
    let mut out = raw.to_owned();
    Zip::from(out.lanes_mut(Axis(2))).and(out14.lanes(Axis(2))).and(mask).for_each(|mut d, o, &m| {
        if m {
            for c in 0..3 {
                d[c] = from14(o[c]);
            }
        }
    });
    out
}

/// `pakon_ice::clean_frame`'s interface: raw (H, W, 3) registered,
/// flat-fielded samples (black at 300), ir (H, W) the 16-bit IR plane ->
/// (cleaned frame, mask of rebuilt pixels). Rebuilt pixels come from DICE,
/// every other one is raw as it was. `negative = false` for slides.
pub fn clean_frame(dice: &mut Dice, raw: ArrayView3<u16>, ir: ArrayView2<u16>, negative: bool) -> Result<(Array3<u16>, Array2<bool>), String> {
    let rgb14 = raw.mapv(to14);
    // Python: to14(ir as f32 + 300); exact for u16
    let ir14 = ir.mapv(|v| (((v as f32 + 300.0) - 300.0) / 4.0).clamp(0.0, 16383.0) as u16);
    let (out14, _) = dice.process(rgb14.view(), ir14.view(), negative)?;
    let mut mask = Array2::<bool>::from_elem(ir.dim(), false);
    Zip::from(&mut mask).and(out14.lanes(Axis(2))).and(rgb14.lanes(Axis(2))).for_each(|m, o, r| *m = o != r);
    Ok((rebuild_cleaned(raw, &out14, &mask), mask))
}

thread_local! {
    static DICE: RefCell<Option<(PathBuf, Dice)>> = const { RefCell::new(None) };
}

/// Run `f` with this thread's `Dice` (built on first use from `dll`, or rebuilt if `dll` changes).
pub fn with_thread_dice<R>(dll: &Path, f: impl FnOnce(&mut Dice) -> Result<R, String>) -> Result<R, String> {
    DICE.with(|cell| {
        let mut slot = cell.borrow_mut();
        if slot.as_ref().is_none_or(|(p, _)| p != dll) {
            *slot = None;
            *slot = Some((dll.to_path_buf(), Dice::new(dll)?));
        }
        f(&mut slot.as_mut().unwrap().1)
    })
}

enum DiceJob {
    Process {
        rgb14: Array3<u16>,
        ir14: Array2<u16>,
        negative: bool,
        reply: mpsc::SyncSender<Result<(Array3<u16>, Counts), String>>,
    },
    Clean {
        rgb14: Array3<u16>,
        ir14: Array2<u16>,
        negative: bool,
        reply: mpsc::SyncSender<Result<(Array3<u16>, Array2<bool>), String>>,
    },
}

/// A persistent, thread-safe pool of [`Dice`] workers whose Unicorn instances and JIT caches stay warm across exports.
pub struct DicePool {
    dll: PathBuf,
    tx: Option<mpsc::Sender<DiceJob>>,
    workers: Vec<std::thread::JoinHandle<()>>,
}

impl DicePool {
    /// Spawn `workers` persistent threads, each holding an initialized [`Dice`] for `dll`.
    pub fn new(dll: &Path, workers: usize) -> Result<Self, String> {
        let count = workers.max(1);
        let (tx, rx) = mpsc::channel::<DiceJob>();
        let rx = Arc::new(Mutex::new(rx));
        let (ready_tx, ready_rx) = mpsc::channel::<Result<(), String>>();
        let mut handles = Vec::with_capacity(count);
        for i in 0..count {
            let dll_path = dll.to_path_buf();
            let rx = Arc::clone(&rx);
            let ready = ready_tx.clone();
            let handle = std::thread::Builder::new()
                .name(format!("dice-worker-{i}"))
                .spawn(move || {
                    let mut dice = match Dice::new(&dll_path) {
                        Ok(d) => {
                            let _ = ready.send(Ok(()));
                            d
                        }
                        Err(e) => {
                            let _ = ready.send(Err(e));
                            return;
                        }
                    };
                    loop {
                        let job = {
                            let guard = rx.lock().unwrap_or_else(|e| e.into_inner());
                            guard.recv()
                        };
                        let Ok(job) = job else { break };
                        match job {
                            DiceJob::Process { rgb14, ir14, negative, reply } => {
                                let _ = reply.send(dice.process(rgb14.view(), ir14.view(), negative));
                            }
                            DiceJob::Clean { rgb14, ir14, negative, reply } => {
                                let res = dice.process(rgb14.view(), ir14.view(), negative).map(|(out14, _)| {
                                    let mut mask = Array2::<bool>::from_elem(ir14.dim(), false);
                                    Zip::from(&mut mask).and(out14.lanes(Axis(2))).and(rgb14.lanes(Axis(2))).for_each(|m, o, r| *m = o != r);
                                    (out14, mask)
                                });
                                let _ = reply.send(res);
                            }
                        }
                    }
                })
                .map_err(|e| format!("failed to spawn dice worker: {e}"))?;
            handles.push(handle);
        }
        drop(ready_tx);
        let mut first_err = None;
        for _ in 0..count {
            if let Ok(Err(e)) = ready_rx.recv() {
                if first_err.is_none() {
                    first_err = Some(e);
                }
            }
        }
        if let Some(e) = first_err {
            drop(tx);
            for h in handles {
                let _ = h.join();
            }
            return Err(e);
        }
        Ok(DicePool { dll: dll.to_path_buf(), tx: Some(tx), workers: handles })
    }

    pub fn dll(&self) -> &Path {
        &self.dll
    }

    pub fn workers(&self) -> usize {
        self.workers.len()
    }

    /// Run `Dice::process` on the next available worker.
    pub fn process(&self, rgb14: ArrayView3<u16>, ir14: ArrayView2<u16>, negative: bool) -> Result<(Array3<u16>, Counts), String> {
        let tx = self.tx.as_ref().ok_or_else(|| "DicePool shut down".to_string())?;
        let (reply, rx) = mpsc::sync_channel(1);
        tx.send(DiceJob::Process { rgb14: rgb14.to_owned(), ir14: ir14.to_owned(), negative, reply })
            .map_err(|_| "DicePool worker exited".to_string())?;
        rx.recv().map_err(|_| "DicePool worker dropped job".to_string())?
    }

    /// Run [`clean_frame`] on the next available worker.
    pub fn clean_frame(&self, raw: ArrayView3<u16>, ir: ArrayView2<u16>, negative: bool) -> Result<(Array3<u16>, Array2<bool>), String> {
        let tx = self.tx.as_ref().ok_or_else(|| "DicePool shut down".to_string())?;
        let rgb14 = raw.mapv(to14);
        let ir14 = ir.mapv(|v| (((v as f32 + 300.0) - 300.0) / 4.0).clamp(0.0, 16383.0) as u16);
        let (reply, rx) = mpsc::sync_channel(1);
        tx.send(DiceJob::Clean { rgb14, ir14, negative, reply }).map_err(|_| "DicePool worker exited".to_string())?;
        let (out14, mask) = rx.recv().map_err(|_| "DicePool worker dropped job".to_string())??;
        Ok((rebuild_cleaned(raw, &out14, &mask), mask))
    }
}

impl Drop for DicePool {
    fn drop(&mut self) {
        drop(self.tx.take());
        for h in self.workers.drain(..) {
            let _ = h.join();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn test_uc() -> Uc {
        let mut uc: Uc = Unicorn::new_with_data(Arch::X86, Mode::MODE_32, State::default()).unwrap();
        uc.mem_map(HEAP_BASE as u64, HEAP_SIZE as u64, Prot::ALL).unwrap();
        uc.get_data_mut().heap = HEAP_BASE;
        uc
    }

    #[test]
    fn alloc_rejects_align_wraparound_and_oob_without_mutating_heap() {
        let mut uc = test_uc();
        let before = uc.get_data().heap;

        // `0xFFFF_FFF5` previously wrapped `align(n, 16) as u32` to `0`!
        assert!(alloc(&mut uc, 0xFFFF_FFF5, None).is_err());
        assert_eq!(uc.get_data().heap, before);
        assert!(alloc(&mut uc, HEAP_SIZE + 1, None).is_err());
        assert_eq!(uc.get_data().heap, before);
        assert!(alloc(&mut uc, 16, None).is_ok());
    }

    #[test]
    fn virtual_alloc_is_page_aligned_and_heap_alloc_zeroes_only_with_flag() {
        let mut uc = test_uc();
        // Bump heap by 16 bytes so it is not 4096-aligned, and seed free list with dirty bytes.
        let p = alloc_aligned(&mut uc, 32, 16, Init::Data(&[0xAA; 32])).unwrap();
        free(&mut uc, p);
        // HeapAlloc without HEAP_ZERO_MEMORY (0) leaves old bytes untouched.
        let p_uninit = alloc_aligned(&mut uc, 32, 16, Init::Uninit).unwrap();
        assert_eq!(p_uninit, p);
        assert_eq!(emu::read(&uc, p_uninit, 4), [0xAA; 4]);
        free(&mut uc, p_uninit);
        // HeapAlloc with HEAP_ZERO_MEMORY (0x8) zeroes reused block.
        let p_zero = alloc_aligned(&mut uc, 32, 16, Init::Zero).unwrap();
        assert_eq!(emu::read(&uc, p_zero, 4), [0u8; 4]);

        // VirtualAlloc alignment must be 0x1000 even after 16-byte HeapAlloc.
        let vp = alloc_aligned(&mut uc, 0x1000, 0x1000, Init::Zero).unwrap();
        assert_eq!(vp & 0xFFF, 0, "VirtualAlloc address {vp:#x} is not 4K-aligned");
    }

    #[test]
    fn close_handle_cleans_threads_and_handles_do_not_collide() {
        let mut uc = test_uc();
        uc.mem_map((STACK_TOP - STACK_SIZE) as u64, STACK_SIZE as u64, Prot::ALL).unwrap();
        uc.mem_map(STUB_BASE as u64, STUB_SPAN as u64, Prot::ALL).unwrap();
        uc.get_data_mut().stubs = vec![Stub::CreateThread, Stub::CloseHandle];

        let sp = STACK_TOP - 0x1000;
        uc.reg_write(RegisterX86::ESP, sp as u64).unwrap();
        let spawn = |uc: &mut Uc| {
            stub(uc, STUB_BASE);
            uc.reg_read(RegisterX86::EAX).unwrap() as u32
        };
        let h1 = spawn(&mut uc);
        let h2 = spawn(&mut uc);
        assert_ne!(h1, h2);
        // Close h1, then create h3: h3 must not collide with h2.
        uc.mem_write((sp + 4) as u64, &h1.to_le_bytes()).unwrap();
        stub(&mut uc, STUB_BASE + 0x10);
        assert!(!uc.get_data().threads.contains_key(&h1));
        assert!(uc.get_data().threads.contains_key(&h2));
        let h3 = spawn(&mut uc);
        assert_ne!(h3, h2);
        assert_eq!(uc.get_data().threads.len(), 2);
    }

    #[test]
    fn process_validates_dims_and_pool_works_when_dll_present() {
        let dll = default_dll(&Path::new(env!("CARGO_MANIFEST_DIR")).join("../../.."));
        if !dll.is_file() {
            return;
        }
        let mut d = Dice::new(&dll).unwrap();
        let bad_rgb = Array3::<u16>::zeros((8, 10, 3));
        let ir = Array2::<u16>::zeros((8, 8));
        assert!(d.process(bad_rgb.view(), ir.view(), true).is_err());
        assert!(d.process(Array3::<u16>::zeros((0, 0, 3)).view(), Array2::<u16>::zeros((0, 0)).view(), true).is_err());

        // Compare DicePool::clean_frame against direct Dice::clean_frame and with_thread_dice.
        let raw = Array3::<u16>::from_elem((32, 32, 3), 20000);
        let ir_full = Array2::<u16>::from_elem((32, 32), 20000);
        let (out1, mask1) = clean_frame(&mut d, raw.view(), ir_full.view(), true).unwrap();
        let pool = DicePool::new(&dll, 1).unwrap();
        let (out2, mask2) = pool.clean_frame(raw.view(), ir_full.view(), true).unwrap();
        assert_eq!(out1, out2);
        assert_eq!(mask1, mask2);
        let (out3, mask3) = with_thread_dice(&dll, |td| clean_frame(td, raw.view(), ir_full.view(), true)).unwrap();
        assert_eq!(out1, out3);
        assert_eq!(mask1, mask3);
    }
}
