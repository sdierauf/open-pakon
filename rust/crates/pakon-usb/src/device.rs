//! The USB transport on `nusb` (port of `pakon_usb.c`): enumeration and
//! classification, the FX2 firmware load, interface claim, bulk send /
//! receive and control transfers. No packet knowledge.
//!
//! Safety: vendor request 0xA2 is refused here, whatever asks for it.

use std::time::{Duration, Instant};

use nusb::transfer::{Buffer, Bulk, ControlIn, ControlOut, ControlType, In, Out, Recipient, TransferError};
use nusb::MaybeFuture;

use crate::fw;

/// One control transfer: `bmRequestType bRequest wValue wIndex wLength`
/// and the OUT data (the shape of a firmware-load step).
pub type Control = fw::Xfer;

/// Pakon's USB vendor.
pub const VID: u16 = 0x0F05;
/// Operational after the firmware load ("Pakon F135-USB Film Scanner").
pub const WARM_PID: u16 = 0xF135;
/// The FX2 EEPROM bootstrap: needs the firmware download.
pub const COLD_PID: u16 = 0xF235;

/// Command frames host -> device.
pub const EP_CMD_OUT: u8 = 0x01;
/// Command reply / status device -> host.
pub const EP_CMD_IN: u8 = 0x81;
/// Bulk image stream device -> host.
pub const EP_IMAGE_IN: u8 = 0x86;
/// Default number of concurrent IN URBs kept in flight for image streaming.
pub const DEFAULT_RING_DEPTH: usize = 8;

/// The vendor request never to issue (pakon-reference safety rules).
const FORBIDDEN_REQUEST: u8 = 0xA2;
const FX2_TIMEOUT: Duration = Duration::from_millis(1000);
const DRAIN_TIMEOUT: Duration = Duration::from_secs(2);

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum UsbError {
    NoDevice,
    Timeout,
    /// The endpoint stalled (the halt was cleared).
    Stall,
    /// A request the safety rules forbid, or a bad argument.
    Refused(String),
    Firmware(String),
    Usb(String),
}

impl std::fmt::Display for UsbError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            UsbError::NoDevice => write!(f, "no Pakon scanner found"),
            UsbError::Timeout => write!(f, "USB timeout"),
            UsbError::Stall => write!(f, "endpoint stalled"),
            UsbError::Refused(s) => write!(f, "refused: {s}"),
            UsbError::Firmware(s) => write!(f, "firmware: {s}"),
            UsbError::Usb(s) => write!(f, "USB: {s}"),
        }
    }
}

impl std::error::Error for UsbError {}

fn usb(e: impl std::fmt::Display) -> UsbError {
    UsbError::Usb(e.to_string())
}

fn transfer_err(e: TransferError) -> UsbError {
    match e {
        TransferError::Cancelled => UsbError::Timeout,
        TransferError::Stall => UsbError::Stall,
        TransferError::Disconnected => UsbError::NoDevice,
        e => UsbError::Usb(e.to_string()),
    }
}

/// What a Pakon on the bus is.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DevClass {
    /// FX2 bootloader, needs the firmware download.
    Cold,
    /// 0F05:F135, ready for the protocol.
    Warm,
}

/// One device on the bus (the `pakon_probe --list` listing).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DevInfo {
    pub vid: u16,
    pub pid: u16,
    pub bus: String,
    pub address: u8,
    pub class: u8,
    /// bcdDevice.
    pub version: u16,
}

pub fn is_warm_id(vid: u16, pid: u16) -> bool {
    vid == VID && pid == WARM_PID
}

/// Everything on the bus.
pub fn list() -> Result<Vec<DevInfo>, UsbError> {
    Ok(nusb::list_devices()
        .wait()
        .map_err(usb)?
        .map(|d| DevInfo { vid: d.vendor_id(), pid: d.product_id(), bus: d.bus_id().to_string(), address: d.device_address(), class: d.class(), version: d.device_version() })
        .collect())
}

/// Whether a warm or cold Pakon is present (warm wins).
pub fn find() -> Result<DevClass, UsbError> {
    let all = list()?;
    if all.iter().any(|d| is_warm_id(d.vid, d.pid)) {
        Ok(DevClass::Warm)
    } else if all.iter().any(|d| d.vid == VID && d.pid == COLD_PID) {
        Ok(DevClass::Cold)
    } else {
        Err(UsbError::NoDevice)
    }
}

fn open_ids(vid: u16, pid: u16) -> Result<nusb::Device, UsbError> {
    let info = nusb::list_devices().wait().map_err(usb)?.find(|d| d.vendor_id() == vid && d.product_id() == pid).ok_or(UsbError::NoDevice)?;
    info.open().wait().map_err(usb)
}

fn claim(dev: &nusb::Device, ifc: u8) -> Result<nusb::Interface, UsbError> {
    #[cfg(target_os = "linux")]
    let r = dev.detach_and_claim_interface(ifc).wait();
    #[cfg(not(target_os = "linux"))]
    let r = dev.claim_interface(ifc).wait();
    r.map_err(|e| UsbError::Usb(format!("claim interface {ifc}: {e}")))
}

fn control_type(bm: u8) -> Result<(ControlType, Recipient), UsbError> {
    let ct = match (bm >> 5) & 3 {
        0 => ControlType::Standard,
        1 => ControlType::Class,
        2 => ControlType::Vendor,
        _ => return Err(UsbError::Refused(format!("reserved request type {bm:#04x}"))),
    };
    let rc = match bm & 0x1F {
        0 => Recipient::Device,
        1 => Recipient::Interface,
        2 => Recipient::Endpoint,
        _ => Recipient::Other,
    };
    Ok((ct, rc))
}

fn check_request(bm: u8, request: u8) -> Result<(), UsbError> {
    let ty = (bm >> 5) & 3;
    if ty == 3 {
        return Err(UsbError::Refused(format!("reserved request type {bm:#04x}")));
    }
    if ty == 2 && request == FORBIDDEN_REQUEST {
        return Err(UsbError::Refused(format!("vendor request {FORBIDDEN_REQUEST:#04x}")));
    }
    Ok(())
}

/// A control transfer on a claimed interface: IN returns up to `length`
/// bytes, OUT sends `data`.
fn control(intf: &nusb::Interface, x: &Control, timeout: Duration) -> Result<Vec<u8>, UsbError> {
    check_request(x.request_type, x.request)?;
    let (control_type, recipient) = control_type(x.request_type)?;
    let (request, value, index) = (x.request, x.value, x.index);
    if x.request_type & 0x80 != 0 {
        intf.control_in(ControlIn { control_type, recipient, request, value, index, length: x.length }, timeout).wait().map_err(transfer_err)
    } else {
        intf.control_out(ControlOut { control_type, recipient, request, value, index, data: &x.data }, timeout).wait().map_err(transfer_err)?;
        Ok(vec![])
    }
}

/// A device-level control transfer, no interface claimed (macOS, Linux):
/// the cold FX2 may have no active configuration, so no interface 0.
#[cfg(not(windows))]
fn control_dev(dev: &nusb::Device, x: &Control, timeout: Duration) -> Result<Vec<u8>, UsbError> {
    check_request(x.request_type, x.request)?;
    let (control_type, recipient) = control_type(x.request_type)?;
    let (request, value, index) = (x.request, x.value, x.index);
    if x.request_type & 0x80 != 0 {
        dev.control_in(ControlIn { control_type, recipient, request, value, index, length: x.length }, timeout).wait().map_err(transfer_err)
    } else {
        dev.control_out(ControlOut { control_type, recipient, request, value, index, data: &x.data }, timeout).wait().map_err(transfer_err)?;
        Ok(vec![])
    }
}

/// Wait for the warm device after a firmware load (polls every 200 ms).
fn wait_for_warm(limit: Duration) -> Result<(), UsbError> {
    let t0 = Instant::now();
    loop {
        if find() == Ok(DevClass::Warm) {
            return Ok(());
        }
        if t0.elapsed() > limit {
            return Err(UsbError::Timeout);
        }
        std::thread::sleep(Duration::from_millis(200));
    }
}

fn run_fw(xfers: &[fw::Xfer], personality_at: Option<usize>) -> Result<usize, UsbError> {
    let dev = open_ids(VID, COLD_PID)?;
    // As the C driver: claim interface 0 when there is one, else (an
    // unconfigured cold FX2) send on the device itself.
    let intf = claim(&dev, 0).ok();
    #[cfg(windows)]
    if intf.is_none() {
        return Err(UsbError::Usb("claim interface 0 of the cold device failed (is WinUSB installed?)".into()));
    }
    let mut late_errors = 0;
    for (i, x) in xfers.iter().enumerate() {
        let r = match &intf {
            Some(intf) => control(intf, x, FX2_TIMEOUT),
            #[cfg(not(windows))]
            None => control_dev(&dev, x, FX2_TIMEOUT),
            #[cfg(windows)]
            None => unreachable!(),
        };
        match r {
            Err(e) => {
                // Only the final run (CPUCS = 0) may fail as the device renumerates.
                if i + 2 >= xfers.len() {
                    late_errors += 1;
                    continue;
                }
                return Err(UsbError::Firmware(format!("transfer {i} req={:#04x} val={:#06x}: {e}", x.request, x.value)));
            }
            Ok(data) => {
                if Some(i) == personality_at {
                    tracing_hex("personality", &data);
                    if data.len() != 8 || !fw::personality_is_f135(&data) {
                        return Err(UsbError::Firmware(
                            "personality is not F235_AA07 (F-135/F-135+); not loading Pakon7.hex. Power-cycle.".into(),
                        ));
                    }
                }
            }
        }
    }
    Ok(late_errors)
}

fn tracing_hex(tag: &str, b: &[u8]) {
    if crate::debug_level() >= 2 {
        eprintln!("{tag}: {}", b.iter().map(|x| format!("{x:02x}")).collect::<Vec<_>>().join(" "));
    }
}

/// Load the firmware from Intel HEX (the stage-1 loader and the main image)
/// into the cold FX2, refusing the main image unless the loader reports the
/// F-135/F-135+ personality; waits for the warm device.
pub fn load_firmware_hex(stage1: &str, main_image: &str) -> Result<(), UsbError> {
    let seq = fw::build(stage1, main_image).map_err(|e| UsbError::Firmware(e.to_string()))?;
    let late = run_fw(&seq.xfers, Some(seq.personality_at))?;
    if crate::debug_level() >= 1 {
        eprintln!("sent {} firmware transfers from HEX ({late} late USB errors); waiting for {VID:04x}:{WARM_PID:04x}", seq.xfers.len());
    }
    wait_for_warm(Duration::from_secs(5))
}

/// Replay a captured firmware-load script (`.pakfw`).
pub fn load_firmware_script(text: &str) -> Result<(), UsbError> {
    let xfers = fw::parse_pakfw(text);
    if xfers.is_empty() {
        return Err(UsbError::Firmware("no transfers in the script".into()));
    }
    run_fw(&xfers, None)?;
    wait_for_warm(Duration::from_secs(5))
}

/// A firmware file's text.
fn read_firmware(path: &std::path::Path) -> Result<String, UsbError> {
    std::fs::read_to_string(path).map_err(|e| UsbError::Firmware(format!("cannot read '{}': {e}", path.display())))
}

/// [`load_firmware_hex`] from the two HEX files.
pub fn load_firmware_hex_files(stage1: &std::path::Path, main_image: &std::path::Path) -> Result<(), UsbError> {
    load_firmware_hex(&read_firmware(stage1)?, &read_firmware(main_image)?)
}

/// [`load_firmware_script`] from a `.pakfw` file.
pub fn load_firmware_script_file(path: &std::path::Path) -> Result<(), UsbError> {
    load_firmware_script(&read_firmware(path)?)
}

/// One endpoint's description.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct EndpointInfo {
    pub address: u8,
    pub attributes: u8,
    pub max_packet: u16,
    pub interface: u8,
    pub altsetting: u8,
}

/// Round `chunk_size` up to a non-zero multiple of `max_packet_size`.
pub fn align_chunk_size(chunk_size: usize, max_packet_size: usize) -> usize {
    let mps = max_packet_size.max(1);
    chunk_size.div_ceil(mps).max(1) * mps
}

fn drain_endpoint(ep: &mut nusb::Endpoint<Bulk, In>) {
    if ep.pending() == 0 {
        return;
    }
    ep.cancel_all();
    let deadline = Instant::now() + DRAIN_TIMEOUT;
    while ep.pending() > 0 {
        let rem = deadline.saturating_duration_since(Instant::now());
        if ep.wait_next_complete(rem).is_none() {
            break;
        }
    }
}

/// Remaining bytes from a completion larger than the caller's read slice,
/// plus an optional deferred error (e.g. `UsbError::Stall` after partial data).
#[derive(Debug)]
struct Leftover {
    buf: Buffer,
    pos: usize,
    len: usize,
    pending_err: Option<UsbError>,
}

#[derive(Debug)]
enum LeftoverStep {
    Data { n: usize, resubmit: Option<Buffer> },
    Err(UsbError),
}

impl Leftover {
    /// Drain as many bytes as fit into `dst`, returning the step and the updated
    /// leftover state. When bytes are exhausted and no error is pending, the
    /// underlying `Buffer` is returned in `resubmit` so the ring can reuse it.
    fn drain_into(mut self, dst: &mut [u8]) -> (LeftoverStep, Option<Self>) {
        if self.pos < self.len {
            let n = (self.len - self.pos).min(dst.len());
            dst[..n].copy_from_slice(&self.buf[self.pos..self.pos + n]);
            self.pos += n;
            if self.pos < self.len || self.pending_err.is_some() {
                return (LeftoverStep::Data { n, resubmit: None }, Some(self));
            }
            return (LeftoverStep::Data { n, resubmit: Some(self.buf) }, None);
        }
        if let Some(err) = self.pending_err.take() {
            (LeftoverStep::Err(err), None)
        } else {
            (LeftoverStep::Data { n: 0, resubmit: Some(self.buf) }, None)
        }
    }
}

/// Split a completed IN buffer into `dst` and optional `Leftover`.
fn slice_completion(
    buf_in: Buffer,
    actual_len: usize,
    pending_err: Option<UsbError>,
    dst: &mut [u8],
) -> (usize, Option<Leftover>, Option<Buffer>) {
    let actual = actual_len.min(buf_in.len());
    let take = actual.min(dst.len());
    dst[..take].copy_from_slice(&buf_in[..take]);
    if take < actual || pending_err.is_some() {
        let lo = Leftover { buf: buf_in, pos: take, len: actual, pending_err };
        (take, Some(lo), None)
    } else {
        (take, None, Some(buf_in))
    }
}

/// Multi-URB bulk IN ring on `nusb::Endpoint<Bulk, In>`. Keeps `depth` URBs
/// submitted in the host controller queue so the scanner's FX2 FIFO never
/// stalls waiting for the next host transfer between reads.
pub struct RingStream {
    ep: Option<nusb::Endpoint<Bulk, In>>,
    aligned_chunk: usize,
    depth: usize,
    leftover: Option<Leftover>,
}

impl RingStream {
    /// Create a new `RingStream` and prime `depth` URBs of `chunk_size` (rounded
    /// up to whole packets).
    pub fn new(mut ep: nusb::Endpoint<Bulk, In>, chunk_size: usize, depth: usize) -> Self {
        drain_endpoint(&mut ep);
        let aligned_chunk = align_chunk_size(chunk_size, ep.max_packet_size());
        let depth = depth.max(1);
        let mut ring = Self { ep: Some(ep), aligned_chunk, depth, leftover: None };
        ring.refill();
        ring
    }

    fn refill(&mut self) {
        let Some(ep) = self.ep.as_mut() else { return };
        while ep.pending() < self.depth {
            let buf = ep.allocate(self.aligned_chunk);
            ep.submit(buf);
        }
    }

    fn finish_completion(&mut self, buf_in: Buffer, actual_len: usize, pending_err: Option<UsbError>, dst: &mut [u8]) -> usize {
        let (n, lo, resubmit) = slice_completion(buf_in, actual_len, pending_err, dst);
        self.leftover = lo;
        if let Some(mut b) = resubmit {
            b.clear();
            if let Some(ep) = self.ep.as_mut() {
                ep.submit(b);
            }
            self.refill();
        }
        tracing_hex_level(4, "recv", &dst[..n.min(64)]);
        n
    }

    /// Read up to `buf.len()` bytes from the ring, waiting up to `timeout`.
    /// On timeout, pending URBs stay queued to keep the pipeline warm.
    pub fn read(&mut self, buf: &mut [u8], timeout: Duration) -> Result<usize, UsbError> {
        if buf.is_empty() {
            return Ok(0);
        }
        if let Some(lo) = self.leftover.take() {
            let (step, next) = lo.drain_into(buf);
            self.leftover = next;
            match step {
                LeftoverStep::Data { n, resubmit } => {
                    if let Some(mut b) = resubmit {
                        b.clear();
                        if let Some(ep) = self.ep.as_mut() {
                            ep.submit(b);
                        }
                        self.refill();
                    }
                    if n > 0 {
                        tracing_hex_level(4, "recv", &buf[..n.min(64)]);
                    }
                    return Ok(n);
                }
                LeftoverStep::Err(e) => return Err(e),
            }
        }
        self.refill();
        let deadline = Instant::now() + timeout;
        loop {
            let rem = deadline.saturating_duration_since(Instant::now());
            let Some(mut c) = self.ep.as_mut().and_then(|ep| ep.wait_next_complete(rem)) else {
                // Do not cancel pending URBs: keep pipeline warm.
                return Err(UsbError::Timeout);
            };
            match c.status {
                Ok(()) => {
                    if c.actual_len == 0 {
                        c.buffer.clear();
                        if let Some(ep) = self.ep.as_mut() {
                            ep.submit(c.buffer);
                        }
                        continue;
                    }
                    return Ok(self.finish_completion(c.buffer, c.actual_len, None, buf));
                }
                Err(TransferError::Cancelled) => {
                    if c.actual_len > 0 {
                        return Ok(self.finish_completion(c.buffer, c.actual_len, None, buf));
                    }
                    return Err(UsbError::Timeout);
                }
                Err(TransferError::Stall) => {
                    let c_buf = c.buffer;
                    let actual_len = c.actual_len;
                    self.drain();
                    if let Some(ep) = self.ep.as_mut() {
                        if ep.pending() == 0 {
                            let _ = ep.clear_halt().wait();
                        }
                    }
                    if actual_len > 0 {
                        return Ok(self.finish_completion(c_buf, actual_len, Some(UsbError::Stall), buf));
                    }
                    return Err(UsbError::Stall);
                }
                Err(e) => {
                    self.drain();
                    return Err(transfer_err(e));
                }
            }
        }
    }

    /// Cancel and drain all pending URBs and discard any leftover bytes.
    pub fn drain(&mut self) {
        self.leftover = None;
        if let Some(ep) = self.ep.as_mut() {
            drain_endpoint(ep);
        }
    }

    /// Drain pending URBs and return the underlying endpoint.
    pub fn stop(mut self) -> nusb::Endpoint<Bulk, In> {
        self.drain();
        self.ep.take().expect("RingStream endpoint already taken")
    }
}

impl Drop for RingStream {
    fn drop(&mut self) {
        self.drain();
    }
}

enum ImageEp {
    Idle(nusb::Endpoint<Bulk, In>),
    Streaming(RingStream),
    None,
}

/// The open warm scanner, interface 0 claimed.
pub struct Device {
    dev: nusb::Device,
    intf: nusb::Interface,
    vid: u16,
    pid: u16,
    cmd_out: nusb::Endpoint<Bulk, Out>,
    cmd_in: nusb::Endpoint<Bulk, In>,
    image_in: ImageEp,
}

impl Device {
    /// [`Device::open`] for a command that needs the scanner: the error as the
    /// line to show, with what is needed.
    pub fn open_for_use() -> Result<Device, String> {
        Device::open().map_err(|e| format!("open device failed: {e} (need operational {VID:04X}:{WARM_PID:04X} on the host)"))
    }

    /// Open the warm scanner and claim interface 0, alt setting 0.
    pub fn open() -> Result<Device, UsbError> {
        let info = nusb::list_devices().wait().map_err(usb)?.find(|d| is_warm_id(d.vendor_id(), d.product_id())).ok_or(UsbError::NoDevice)?;
        let (vid, pid) = (info.vendor_id(), info.product_id());
        let dev = info.open().wait().map_err(usb)?;
        let intf = claim(&dev, 0)?;
        intf.set_alt_setting(0).wait().map_err(|e| UsbError::Usb(format!("set alt setting 0: {e}")))?;
        let cmd_out = intf.endpoint::<Bulk, Out>(EP_CMD_OUT).map_err(usb)?;
        let cmd_in = intf.endpoint::<Bulk, In>(EP_CMD_IN).map_err(usb)?;
        let image_in = match intf.endpoint::<Bulk, In>(EP_IMAGE_IN) {
            Ok(ep) => ImageEp::Idle(ep),
            Err(_) => ImageEp::None,
        };
        Ok(Device { dev, intf, vid, pid, cmd_out, cmd_in, image_in })
    }

    /// Start (or restart) multi-URB streaming on `EP_IMAGE_IN`.
    pub fn start_image_stream(&mut self, chunk_size: usize, depth: usize) -> Result<(), UsbError> {
        let ep = match std::mem::replace(&mut self.image_in, ImageEp::None) {
            ImageEp::Idle(ep) => ep,
            ImageEp::Streaming(ring) => ring.stop(),
            ImageEp::None => return Err(UsbError::Refused("no image endpoint".into())),
        };
        self.image_in = ImageEp::Streaming(RingStream::new(ep, chunk_size, depth));
        Ok(())
    }

    /// Stop multi-URB streaming on `EP_IMAGE_IN` and drain any pending URBs.
    pub fn stop_image_stream(&mut self) {
        self.image_in = match std::mem::replace(&mut self.image_in, ImageEp::None) {
            ImageEp::Streaming(ring) => ImageEp::Idle(ring.stop()),
            other => other,
        };
    }

    pub fn ids(&self) -> (u16, u16) {
        (self.vid, self.pid)
    }

    /// The active configuration's endpoints.
    pub fn endpoints(&self) -> Vec<EndpointInfo> {
        let Ok(cfg) = self.dev.active_configuration() else { return vec![] };
        cfg.interface_alt_settings()
            .flat_map(|alt| {
                let (i, a) = (alt.interface_number(), alt.alternate_setting());
                alt.endpoints()
                    .map(move |e| EndpointInfo { address: e.address(), attributes: e.transfer_type() as u8, max_packet: e.max_packet_size() as u16, interface: i, altsetting: a })
                    .collect::<Vec<_>>()
            })
            .collect()
    }

    /// Write `data` on an OUT endpoint (only EP 0x01 here).
    pub fn send(&mut self, ep: u8, data: &[u8], timeout: Duration) -> Result<usize, UsbError> {
        if ep != EP_CMD_OUT {
            return Err(UsbError::Refused(format!("no OUT endpoint {ep:#04x}")));
        }
        tracing_hex_level(4, "send", data);
        let mut buf = Buffer::new(data.len());
        buf.extend_from_slice(data);
        let c = self.cmd_out.transfer_blocking(buf, timeout);
        let n = c.actual_len;
        match c.status {
            Ok(()) => Ok(n),
            Err(TransferError::Stall) => {
                let _ = self.cmd_out.clear_halt().wait();
                Err(UsbError::Stall)
            }
            Err(e) => Err(transfer_err(e)),
        }
    }

    /// Read up to `buf.len()` bytes from an IN endpoint (0x81 or 0x86). The
    /// request is rounded up to whole packets as the host controller wants;
    /// a device sending more than `buf` holds is an error.
    pub fn recv(&mut self, ep: u8, buf: &mut [u8], timeout: Duration) -> Result<usize, UsbError> {
        let endpoint = match ep {
            EP_CMD_IN => &mut self.cmd_in,
            EP_IMAGE_IN => match &mut self.image_in {
                ImageEp::Streaming(ring) => return ring.read(buf, timeout),
                ImageEp::Idle(endpoint) => endpoint,
                ImageEp::None => return Err(UsbError::Refused("no image endpoint".into())),
            },
            _ => return Err(UsbError::Refused(format!("no IN endpoint {ep:#04x}"))),
        };
        if buf.is_empty() {
            return Ok(0);
        }
        drain_endpoint(endpoint);
        let want = align_chunk_size(buf.len(), endpoint.max_packet_size());
        let c = endpoint.transfer_blocking(Buffer::new(want), timeout);
        if matches!(c.status, Err(TransferError::Stall)) {
            let _ = endpoint.clear_halt().wait();
        }
        finish_recv(ep, buf, c.status, c.actual_len, &c.buffer)
    }

    /// An EP0 control transfer; IN returns up to `length` bytes.
    pub fn control(&self, x: &Control, timeout: Duration) -> Result<Vec<u8>, UsbError> {
        control(&self.intf, x, timeout)
    }
}

fn finish_recv(ep: u8, buf: &mut [u8], status: Result<(), TransferError>, actual_len: usize, src: &[u8]) -> Result<usize, UsbError> {
    match status {
        Ok(()) => {
            if actual_len > buf.len() {
                return Err(UsbError::Usb(format!("endpoint {ep:#04x}: {actual_len} bytes for a {} byte buffer", buf.len())));
            }
            buf[..actual_len].copy_from_slice(&src[..actual_len]);
            if actual_len > 0 {
                tracing_hex_level(4, "recv", &buf[..actual_len.min(64)]);
            }
            Ok(actual_len)
        }
        Err(TransferError::Cancelled) if actual_len > 0 => {
            let n = actual_len.min(buf.len());
            buf[..n].copy_from_slice(&src[..n]);
            tracing_hex_level(4, "recv", &buf[..n.min(64)]);
            Ok(n)
        }
        Err(e) => Err(transfer_err(e)),
    }
}

fn tracing_hex_level(level: u8, tag: &str, b: &[u8]) {
    if crate::debug_level() >= level {
        tracing_hex(tag, b);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn forbidden_vendor_request() {
        assert!(check_request(0x40, 0xA2).is_err());
        assert!(check_request(0xC0, 0xA2).is_err());
        assert!(matches!(check_request(0x60, 0xA2), Err(UsbError::Refused(_))));
        assert!(matches!(check_request(0xE0, 0xA2), Err(UsbError::Refused(_))));
        assert!(matches!(check_request(0x60, 0xA0), Err(UsbError::Refused(_))));
        assert!(matches!(check_request(0xE0, 0x00), Err(UsbError::Refused(_))));
        assert!(matches!(control_type(0x60), Err(UsbError::Refused(_))));
        assert!(matches!(control_type(0xE0), Err(UsbError::Refused(_))));
        assert!(check_request(0x40, 0xA0).is_ok());
        assert!(check_request(0x00, 0xA2).is_ok()); // a standard request numbered 0xA2 is not the vendor one
    }

    #[test]
    fn recv_keeps_partial_bytes_on_timeout() {
        let mut buf = [0u8; 8];
        let src = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10];
        assert_eq!(finish_recv(EP_IMAGE_IN, &mut buf, Err(TransferError::Cancelled), 5, &src), Ok(5));
        assert_eq!(&buf[..5], &[1, 2, 3, 4, 5]);
        assert_eq!(finish_recv(EP_IMAGE_IN, &mut buf, Err(TransferError::Cancelled), 10, &src), Ok(8));
        assert_eq!(buf, [1, 2, 3, 4, 5, 6, 7, 8]);
        assert_eq!(finish_recv(EP_IMAGE_IN, &mut buf, Err(TransferError::Cancelled), 0, &src), Err(UsbError::Timeout));
        assert!(matches!(finish_recv(EP_IMAGE_IN, &mut buf, Ok(()), 10, &src), Err(UsbError::Usb(_))));
    }

    #[test]
    fn listing_does_not_fail() {
        // No scanner needed: the bus listing itself must work.
        let _ = list();
    }

    #[test]
    fn packet_size_alignment() {
        assert_eq!(align_chunk_size(0, 512), 512);
        assert_eq!(align_chunk_size(1, 512), 512);
        assert_eq!(align_chunk_size(512, 512), 512);
        assert_eq!(align_chunk_size(513, 512), 1024);
        assert_eq!(align_chunk_size(20480, 512), 20480);
        assert_eq!(align_chunk_size(100, 64), 128);
        assert_eq!(align_chunk_size(100, 0), 100);
    }

    #[test]
    fn leftover_split_reads_and_drain() {
        // Exact fit returns buffer for immediate resubmission and no leftover.
        let mut dst = [0u8; 4];
        let (n, lo, resubmit) = slice_completion(Buffer::from(vec![10, 20, 30, 40]), 4, None, &mut dst);
        assert_eq!(n, 4);
        assert_eq!(dst, [10, 20, 30, 40]);
        assert!(lo.is_none());
        assert!(resubmit.is_some());

        // Oversized completion splits across multiple smaller reads, resubmitting only when exhausted.
        let src: Vec<u8> = (1..=10).collect();
        let mut dst4 = [0u8; 4];
        let (n, mut lo, resubmit) = slice_completion(Buffer::from(src), 10, None, &mut dst4);
        assert_eq!(n, 4);
        assert_eq!(dst4, [1, 2, 3, 4]);
        assert!(resubmit.is_none());

        let (step, next) = lo.take().unwrap().drain_into(&mut dst4);
        lo = next;
        match step {
            LeftoverStep::Data { n, resubmit } => {
                assert_eq!(n, 4);
                assert_eq!(dst4, [5, 6, 7, 8]);
                assert!(resubmit.is_none());
            }
            LeftoverStep::Err(e) => panic!("unexpected err: {e}"),
        }

        let mut dst4 = [0u8; 4];
        let (step, next) = lo.take().unwrap().drain_into(&mut dst4);
        lo = next;
        match step {
            LeftoverStep::Data { n, resubmit } => {
                assert_eq!(n, 2);
                assert_eq!(&dst4[..2], &[9, 10]);
                assert!(resubmit.is_some(), "exhausted leftover returns buffer for resubmit");
            }
            LeftoverStep::Err(e) => panic!("unexpected err: {e}"),
        }
        assert!(lo.is_none());
    }

    #[test]
    fn leftover_delivers_pending_error_after_partial_bytes() {
        // Case 1: partial bytes span multiple reads before pending Stall is delivered.
        let mut dst3 = [0u8; 3];
        let (n, mut lo, resubmit) = slice_completion(Buffer::from(vec![1, 2, 3, 4, 5]), 5, Some(UsbError::Stall), &mut dst3);
        assert_eq!(n, 3);
        assert_eq!(dst3, [1, 2, 3]);
        assert!(resubmit.is_none());

        let (step, next) = lo.take().unwrap().drain_into(&mut dst3);
        lo = next;
        match step {
            LeftoverStep::Data { n, resubmit } => {
                assert_eq!(n, 2);
                assert_eq!(&dst3[..2], &[4, 5]);
                assert!(resubmit.is_none(), "must not resubmit buffer while error is pending");
            }
            LeftoverStep::Err(e) => panic!("unexpected err before bytes drained: {e}"),
        }
        assert!(lo.is_some(), "pending_err stays armed for next read");

        let (step, next) = lo.take().unwrap().drain_into(&mut dst3);
        assert!(next.is_none());
        assert!(matches!(step, LeftoverStep::Err(UsbError::Stall)));

        // Case 2: all partial bytes fit in the first read; pending Stall is delivered on next read.
        let mut dst8 = [0u8; 8];
        let (n, mut lo, resubmit) = slice_completion(Buffer::from(vec![7, 8, 9]), 3, Some(UsbError::Stall), &mut dst8);
        assert_eq!(n, 3);
        assert_eq!(&dst8[..3], &[7, 8, 9]);
        assert!(resubmit.is_none());
        let (step, next) = lo.take().unwrap().drain_into(&mut dst8);
        assert!(next.is_none());
        assert!(matches!(step, LeftoverStep::Err(UsbError::Stall)));
    }
}
