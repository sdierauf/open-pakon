//! The command layer against a simulated scanner.

use std::collections::{HashMap, VecDeque};
use std::time::Duration;

use pakon_proto::setup::{self, Seq, LED_PERIOD_F135};
use pakon_proto::frame::PacketType;
use pakon_scan::cmd::{self, Pic};
use pakon_scan::link::Link;
use pakon_scan::ScanError;

/// Answers every frame like a healthy scanner, with per-(type, addr)
/// queues of overrides (status or flags byte, or a whole reply).
#[derive(Default)]
struct Sim {
    sent: Vec<Vec<u8>>,
    pending: VecDeque<Vec<u8>>,
    status: HashMap<(u8, u8), VecDeque<u8>>,
    replies: HashMap<(u8, u8), VecDeque<Vec<u8>>>,
    images: VecDeque<Vec<u8>>,
    /// Set once the images run out (the operator pressing Stop).
    stop_when_empty: Option<std::sync::Arc<std::sync::atomic::AtomicBool>>,
    stream_starts: usize,
    stream_stops: usize,
    streaming: bool,
}

impl Sim {
    fn queue_status(&mut self, ty: u8, addr: u8, v: &[u8]) {
        self.status.entry((ty, addr)).or_default().extend(v);
    }
}

impl Link for Sim {
    fn send_cmd(&mut self, wire: &[u8], _: Duration) -> Result<usize, ScanError> {
        self.sent.push(wire.to_vec());
        let (ty, a) = (wire[0], wire[2]);
        if let Some(r) = self.replies.get_mut(&(ty, a)).and_then(|q| q.pop_front()) {
            self.pending.push_back(r);
            return Ok(wire.len());
        }
        let st = self.status.get_mut(&(ty, a)).and_then(|q| q.pop_front()).unwrap_or(0);
        let r = match ty {
            1 => {
                let n = wire[3] as usize;
                let mut r = vec![1, (2 + n) as u8, a, st];
                r.extend(std::iter::repeat_n(0, n));
                r
            }
            3 => vec![3, 2, a, st],
            _ => vec![7, 2, a, st],
        };
        self.pending.push_back(r);
        Ok(wire.len())
    }
    fn recv_cmd(&mut self, buf: &mut [u8], _: Duration) -> Result<usize, ScanError> {
        let r = self.pending.pop_front().ok_or(ScanError::Timeout)?;
        buf[..r.len()].copy_from_slice(&r);
        Ok(r.len())
    }
    fn recv_image(&mut self, buf: &mut [u8], _: Duration) -> Result<usize, ScanError> {
        let Some(c) = self.images.pop_front() else {
            if let Some(s) = &self.stop_when_empty {
                s.store(true, std::sync::atomic::Ordering::Relaxed);
            }
            return Err(ScanError::Timeout);
        };
        buf[..c.len()].copy_from_slice(&c);
        Ok(c.len())
    }
    fn control(&mut self, _: &pakon_usb::device::Control, _: Duration) -> Result<Vec<u8>, ScanError> {
        Ok(vec![])
    }
    fn start_image_stream(&mut self, _chunk: usize, _depth: usize) -> Result<(), ScanError> {
        if self.streaming {
            self.stream_stops += 1;
        }
        self.stream_starts += 1;
        self.streaming = true;
        Ok(())
    }
    fn stop_image_stream(&mut self) {
        if self.streaming {
            self.stream_stops += 1;
            self.streaming = false;
        }
    }
}

const T: Duration = Duration::from_millis(100);

#[test]
fn init_sequence_runs_frame_for_frame() {
    let mut seq = Seq::new();
    setup::init(&mut seq, 0x20, 0x24, LED_PERIOD_F135);
    let mut sim = Sim::default();
    cmd::run_seq(&mut sim, &seq, T).unwrap();
    let want: Vec<Vec<u8>> = seq.frames().iter().map(|f| f.to_bytes()).collect();
    assert_eq!(sim.sent, want);
}

#[test]
fn busy_poll_repeats_until_free() {
    let mut seq = Seq::new();
    seq.push(PacketType::ReadStatus, &[0x20]);
    let mut sim = Sim::default();
    sim.queue_status(3, 0x20, &[1, 1, 1, 0]);
    cmd::run_seq(&mut sim, &seq, T).unwrap();
    assert_eq!(sim.sent.len(), 4);
    let mut sim = Sim::default();
    sim.queue_status(3, 0x20, &[0x20]);
    assert_eq!(cmd::run_seq(&mut sim, &seq, T), Err(ScanError::Status(0x20)));
    // 0x04 is an error from a controller, not from the host
    let mut sim = Sim::default();
    sim.queue_status(3, 0x20, &[0x04]);
    assert_eq!(cmd::run_seq(&mut sim, &seq, T), Err(ScanError::Status(0x04)));
    let mut host = Seq::new();
    host.push(PacketType::ReadStatus, &[0x10]);
    let mut sim = Sim::default();
    sim.queue_status(3, 0x10, &[0x04]);
    assert!(cmd::run_seq(&mut sim, &host, T).is_ok());
}

#[test]
fn write_retries_and_errors() {
    let mut seq = Seq::new();
    seq.push(PacketType::Write, &[0x24, 0x01, 0xA2, 0x00]);
    let mut sim = Sim::default();
    sim.queue_status(2, 0x24, &[3, 6, 0]);
    cmd::run_seq(&mut sim, &seq, T).unwrap();
    assert_eq!(sim.sent.len(), 3);
    let mut sim = Sim::default();
    sim.queue_status(2, 0x24, &[9, 9, 9]);
    assert_eq!(cmd::run_seq(&mut sim, &seq, T), Err(ScanError::Status(9)));
    let mut sim = Sim::default();
    sim.queue_status(2, 0x24, &[1]);
    assert_eq!(cmd::run_seq(&mut sim, &seq, T), Err(ScanError::Status(1)));
    assert_eq!(sim.sent.len(), 1);
    let mut sim = Sim::default();
    sim.queue_status(2, 0x24, &[8]);
    assert!(cmd::run_seq(&mut sim, &seq, T).is_ok());
}

#[test]
fn unsafe_sequences_send_nothing() {
    for addr in [0x22u8, 0x26, 0x42, 0x46] {
        let mut seq = Seq::new();
        seq.push(PacketType::Write, &[0x20, 0x01, 0x80, 0x00]);
        seq.push(PacketType::Command, &[addr, 0x00, 0x0C]);
        let mut sim = Sim::default();
        assert!(matches!(cmd::run_seq(&mut sim, &seq, T), Err(ScanError::Param(_))));
        assert!(sim.sent.is_empty(), "nothing may go out before the check");
    }
}

#[test]
fn pic_probe() {
    let mut sim = Sim::default();
    assert_eq!(cmd::probe_pic(&mut sim, 0x20, T), Pic::Present);
    assert_eq!(sim.sent, vec![vec![4, 3, 0x20, 0, 0]]);
    sim.queue_status(4, 0x40, &[1]);
    assert_eq!(cmd::probe_pic(&mut sim, 0x40, T), Pic::Absent);
    sim.queue_status(4, 0x44, &[9]);
    assert_eq!(cmd::probe_pic(&mut sim, 0x44, T), Pic::Error(9));
    // a reply from the wrong address concludes nothing
    sim.replies.entry((4, 0x24)).or_default().push_back(vec![7, 2, 0x20, 0]);
    assert_eq!(cmd::probe_pic(&mut sim, 0x24, T), Pic::Error(0xFF));
}

#[test]
fn event_service_acks_low_then_scn() {
    let mut sim = Sim::default();
    // idle: one host poll, nothing else
    let ev = cmd::service_events(&mut sim, 0x20, 0x24, T, None).unwrap();
    assert_eq!((ev.host_flags, ev.serviced, sim.sent.len()), (0, 0, 1));

    let mut sim = Sim::default();
    sim.queue_status(3, 0x10, &[0x80]);
    sim.replies.entry((1, 0x20)).or_default().push_back(vec![1, 3, 0x20, 0x80, 0x02]);
    sim.replies.entry((1, 0x24)).or_default().push_back(vec![1, 3, 0x24, 0x00, 0x00]);
    let ev = cmd::service_events(&mut sim, 0x20, 0x24, T, None).unwrap();
    assert_eq!((ev.host_flags, ev.serviced, ev.low_status), (0x80, 1, 0x02));
    let mut seq = Seq::new();
    setup::event_followup(&mut seq, 0x20, 0x02, true);
    let mut want = vec![vec![3, 1, 0x10], setup::event_read_frame(0x20).to_bytes()];
    want.extend(seq.frames().iter().map(|f| f.to_bytes()));
    want.push(setup::event_read_frame(0x24).to_bytes());
    assert_eq!(sim.sent, want);
}

fn image_chunk(level: u16) -> Vec<u8> {
    (0..pakon_scan::calib::CHUNK / 2).flat_map(|_| level.to_le_bytes()).collect()
}

fn f135_state() -> setup::SetupState {
    let mut seq = Seq::new();
    setup::init(&mut seq, 0x20, 0x24, LED_PERIOD_F135)
}

#[test]
fn scan_loop_stops_after_the_strip() {
    use pakon_scan::scan::{self, WHITE_FRAC_CODE_PCT, WHITE_THRESH_CODE};
    let mut sim = Sim::default();
    sim.images.extend((0..5).map(|_| image_chunk(2400))); // dim leader
    sim.images.extend((0..3).map(|_| image_chunk(60000))); // open gate before the film
    sim.images.extend((0..10).map(|_| image_chunk(15000))); // film
    sim.images.extend((0..40).map(|_| image_chunk(60000))); // open gate after it
    let mut img = Vec::new();
    let stop = std::sync::atomic::AtomicBool::new(false);
    let mut roll = pakon_proto::dx::Roll::new();
    let mut lines = Vec::new();
    let st = f135_state();
    let s = scan::scan_loop(&mut sim, &st, &mut img, pakon_scan::calib::CHUNK / 5, T, 0, (WHITE_THRESH_CODE, WHITE_FRAC_CODE_PCT), &stop, &mut roll, None, &mut |l| lines.push(l.to_string())).unwrap();
    assert!(s.film_seen);
    assert_eq!(s.reads, 5 + 3 + 10 + 24, "stops on the 24th open-gate chunk after film");
    assert_eq!(img.len() as u64, s.bytes);
    assert_eq!(sim.images.len(), 16);
    assert!(lines.iter().any(|l| l.contains("film detected")));
    assert!(lines.iter().any(|l| l.contains("end-of-roll")));
    assert_eq!((sim.stream_starts, sim.stream_stops, sim.streaming), (1, 1, false));
}

/// As the scanners send it: open gate from the motor start until the film
/// arrives. Only the last 200 rows of it are written, for a roll or the
/// first strip.
#[test]
fn open_gate_before_the_film_is_not_written() {
    use pakon_scan::scan::{self, StripMode, WHITE_FRAC_CODE_PCT, WHITE_THRESH_CODE};
    use std::sync::{atomic::AtomicBool, Arc};
    let chunk = pakon_scan::calib::CHUNK;
    let row = chunk / 5; // 5 rows per chunk: 200 rows = 40 chunks
    for strips in [None, Some(StripMode { pitch: 3206, trigger: 1 })] {
        let stop = Arc::new(AtomicBool::new(false));
        let mut sim = Sim { stop_when_empty: Some(stop.clone()), ..Default::default() };
        sim.images.extend((0..300).map(|_| image_chunk(60000))); // open gate
        sim.images.extend((0..10).map(|_| image_chunk(2300))); // dense leader
        sim.images.extend((0..10).map(|_| image_chunk(15000))); // film
        sim.images.extend((0..30).map(|_| image_chunk(60000)));
        let mut img = Vec::new();
        let st = f135_state();
        let s = scan::scan_loop(&mut sim, &st, &mut img, row, T, 0, (WHITE_THRESH_CODE, WHITE_FRAC_CODE_PCT), &stop, &mut pakon_proto::dx::Roll::new(), strips, &mut |_| {}).unwrap();
        assert!(s.film_seen);
        assert_eq!(s.bytes, (300 + 20 + if strips.is_some() { 30 } else { 24 }) as u64 * chunk as u64);
        assert_eq!(s.written, (40 + 20 + 24) as u64 * chunk as u64, "the gate's last 200 rows, the leader, the film, the tail");
        assert_eq!(img.len() as u64, s.written);
        assert!(img[..40 * chunk].chunks(2).all(|b| u16::from_le_bytes([b[0], b[1]]) == 60000));
        if strips.is_some() {
            assert_eq!((s.strips[0].start, s.strips[0].film), (0, 250), "film after the 200-row lead and the leader");
        }
        assert_eq!((sim.stream_starts, sim.stream_stops, sim.streaming), (1, 1, false));
    }
}

#[test]
fn scan_loop_honours_stop_and_no_film() {
    use pakon_scan::scan;
    let mut sim = Sim::default();
    let stop = std::sync::atomic::AtomicBool::new(true);
    let mut roll = pakon_proto::dx::Roll::new();
    let st = f135_state();
    let s = scan::scan_loop(&mut sim, &st, &mut Vec::new(), pakon_scan::calib::CHUNK / 5, T, 0, (40000, 60), &stop, &mut roll, None, &mut |_| {}).unwrap();
    assert_eq!((s.reads, s.film_seen), (0, false));
    assert!(sim.sent.is_empty());
    assert_eq!((sim.stream_starts, sim.stream_stops, sim.streaming), (1, 1, false));
}

#[test]
fn teardown_runs_on_drop() {
    use pakon_scan::scan::Teardown;
    let st = f135_state();
    let mut want = Seq::new();
    setup::teardown(&mut want, &st);
    let want: Vec<Vec<u8>> = want.frames().iter().map(|f| f.to_bytes()).collect();
    let mut sim = Sim::default();
    {
        let _guard = Teardown::new(&mut sim, st, T);
        // an error or a panic here leaves the scope
    }
    assert_eq!(sim.sent, want);
    let mut sim = Sim::default();
    Teardown::new(&mut sim, st, T).finish().unwrap();
    assert_eq!(sim.sent, want, "finish sends it once");
}

#[test]
fn strip_mode_keeps_scanning_between_strips() {
    use pakon_scan::scan::{self, StripMode, WHITE_FRAC_CODE_PCT, WHITE_THRESH_CODE};
    use std::sync::{atomic::AtomicBool, Arc};
    const CHUNKS_ROW: usize = 5; // 5 rows per image chunk
    let row = pakon_scan::calib::CHUNK / CHUNKS_ROW;
    let stop = Arc::new(AtomicBool::new(false));
    let mut sim = Sim { stop_when_empty: Some(stop.clone()), ..Default::default() };
    let push = |sim: &mut Sim, n: usize, level: u16| sim.images.extend((0..n).map(|_| image_chunk(level)));
    push(&mut sim, 5, 2400); // dim leader
    push(&mut sim, 3, 60000); // open gate
    push(&mut sim, 10, 15000); // strip 1
    push(&mut sim, 30, 60000); // its tail, then waiting
    push(&mut sim, 60, 60000); // the operator feeds the next strip
    push(&mut sim, 10, 15000); // strip 2
    push(&mut sim, 30, 60000);
    let m = StripMode { pitch: 3206, trigger: 0x1234 };
    let mut img = Vec::new();
    let mut roll = pakon_proto::dx::Roll::new();
    let mut lines = Vec::new();
    let st = f135_state();
    let s = scan::scan_loop(&mut sim, &st, &mut img, pakon_scan::calib::CHUNK / 5, T, 0, (WHITE_THRESH_CODE, WHITE_FRAC_CODE_PCT), &stop, &mut roll, Some(m), &mut |l| lines.push(l.to_string())).unwrap();
    assert!(s.film_seen);
    assert_eq!(s.reads, 148, "every chunk read: the strip end does not stop it");
    // written: up to strip 1's end (5+3+10+24), the lead (200 rows = 40
    // chunks of the 66 between), strip 2 and its 24 tail chunks
    let chunks = |n: usize| (n * pakon_scan::calib::CHUNK) as u64;
    assert_eq!(s.written, chunks(42 + 40 + 10 + 24));
    assert_eq!(img.len() as u64, s.written);
    assert_eq!(s.strips.len(), 2);
    assert_eq!((s.strips[0].start, s.strips[0].film, s.strips[0].end), (0, 8 * CHUNKS_ROW, 42 * CHUNKS_ROW));
    assert_eq!((s.strips[1].start, s.strips[1].film, s.strips[1].end), (42 * CHUNKS_ROW, 82 * CHUNKS_ROW, 116 * CHUNKS_ROW));
    // LOW 0x91 resent after each strip, then the LED blinks green
    let mut dx = Seq::new();
    setup::dx_start(&mut dx, &st, 0x1234);
    let dx_frame = dx.frames()[0].to_bytes();
    assert_eq!(sim.sent.iter().filter(|f| **f == dx_frame).count(), 2);
    assert!(lines.iter().any(|l| l.contains("strip 1 done")) && lines.iter().any(|l| l.contains("feed strip 2")));
    assert!(lines.iter().any(|l| l.contains("film detected · strip 2")));
    let json = scan::strips_json(row / 2, &s.strips);
    assert!(json.contains("\"row_samples\": 2048") && json.contains("\"start\": 210"));
    assert_eq!((sim.stream_starts, sim.stream_stops, sim.streaming), (1, 1, false));
}

#[test]
fn strip_mode_warns_on_a_long_strip_and_keeps_a_cut_one() {
    use pakon_scan::scan::{self, StripMode, WHITE_FRAC_CODE_PCT, WHITE_THRESH_CODE};
    use std::sync::{atomic::AtomicBool, Arc};
    let row = pakon_scan::calib::CHUNK / 5;
    let stop = Arc::new(AtomicBool::new(false));
    let mut sim = Sim { stop_when_empty: Some(stop.clone()), ..Default::default() };
    sim.images.extend((0..40).map(|_| image_chunk(15000))); // 200 rows, no end
    // a pitch of 20 rows: 6 frames = 125 rows at most
    let m = StripMode { pitch: 20, trigger: 1 };
    let mut lines = Vec::new();
    let s = scan::scan_loop(&mut sim, &f135_state(), &mut Vec::new(), row, T, 0, (WHITE_THRESH_CODE, WHITE_FRAC_CODE_PCT), &stop, &mut pakon_proto::dx::Roll::new(), Some(m), &mut |l| lines.push(l.to_string())).unwrap();
    assert_eq!(lines.iter().filter(|l| l.contains("longer than 6 frames")).count(), 1);
    assert_eq!(s.strips.len(), 1, "Stop mid-strip keeps it");
    assert_eq!((s.strips[0].film, s.strips[0].end), (0, 200));
}

/// One lamp check per second: the `0x83` flags, then the `0x88` temperatures.
fn queue_lamp(sim: &mut Sim, flags: u8, lamp_c: f64) {
    let t = ((lamp_c * 16.0) as i16).to_le_bytes();
    let q = sim.replies.entry((1, 0x20)).or_default();
    q.push_back(vec![1, 3, 0x20, 0, flags]);
    q.push_back(vec![1, 6, 0x20, 0, t[0], t[1], 0x80, 0x01]);
}

#[test]
fn lamp_fault_ends_the_wait() {
    let mut sim = Sim::default();
    queue_lamp(&mut sim, 0x70, 30.0);
    let r = cmd::wait_lamp(&mut sim, 0x20, 0x24, T, Duration::from_secs(300), false, &mut |_, _| {});
    assert_eq!(r, Err(ScanError::Lamp(Some(0x70))));
}

#[test]
fn ignored_lamp_fault_still_stops_a_hot_lamp() {
    let mut sim = Sim::default();
    queue_lamp(&mut sim, 0x70, 45.0);
    let r = cmd::wait_lamp(&mut sim, 0x20, 0x24, T, Duration::from_secs(300), true, &mut |_, _| {});
    assert_eq!(r, Err(ScanError::Lamp(Some(0x70))));
}

#[test]
fn ignored_lamp_fault_waits_for_a_steady_cold_lamp() {
    let mut sim = Sim::default();
    // still warming for three reads, then steady at 30 degC
    for c in [28.0, 29.0, 29.5] {
        queue_lamp(&mut sim, 0x70, c);
    }
    for _ in 0..cmd::LAMP_STEADY_READS {
        queue_lamp(&mut sim, 0x70, 30.0);
    }
    let mut seen = Vec::new();
    let r = cmd::wait_lamp(&mut sim, 0x20, 0x24, T, Duration::from_secs(300), true, &mut |c, _| seen.push(c));
    assert_eq!(r, Ok(()));
    assert_eq!(seen.len(), 3 + cmd::LAMP_STEADY_READS, "goes on only after the steady reads");
    assert!(sim.replies[&(1, 0x20)].is_empty());
}

#[test]
fn cmd_rejects_empty_and_bootloader_non_probes() {
    let mut sim = Sim::default();
    let empty = pakon_proto::frame::Frame::new(PacketType::Command, &[]).unwrap();
    assert!(matches!(cmd::cmd(&mut sim, &empty, true, T), Err(ScanError::Param(_))));
    assert!(sim.sent.is_empty());

    for addr in [0x22u8, 0x26, 0x42, 0x46] {
        let before = sim.sent.len();
        let flash = pakon_proto::frame::Frame::new(PacketType::Command, &[addr, 0x00, 0x0C]).unwrap();
        assert!(matches!(cmd::cmd(&mut sim, &flash, true, T), Err(ScanError::Param(_))));
        let write = pakon_proto::frame::Frame::new(PacketType::Write, &[addr, 0x01, 0x80, 0x00]).unwrap();
        assert!(matches!(cmd::cmd(&mut sim, &write, true, T), Err(ScanError::Param(_))));
        assert_eq!(sim.sent.len(), before);

        let probe = pakon_proto::frame::Frame::new(PacketType::Command, &[addr, 0x00, 0x00]).unwrap();
        assert!(cmd::cmd(&mut sim, &probe, true, T).is_ok());
    }
    assert_eq!(sim.sent.len(), 4);
}

#[test]
fn setup_session_rejects_undecodable_mismatched_and_bootloader() {
    use pakon_proto::eeprom::{Eeprom, TYPE_F135, TYPE_F135_PLUS};
    use pakon_scan::session;

    let sim_plus = || {
        let mut s = Sim::default();
        // F-135+ present (0x44=0), bootloaders absent (0x46=1, 0x26=1), F-135 absent (0x24=1)
        s.queue_status(4, 0x46, &[1]);
        s.queue_status(4, 0x26, &[1]);
        s.queue_status(4, 0x24, &[1]);
        s
    };

    // 1. Undecodable EEPROM (scanner_type = 0) must be rejected even on F-135+.
    let bad = Eeprom::default();
    assert!(!bad.decodable);
    assert!(matches!(session::setup_session(&mut sim_plus(), bad, 16, false, T, &mut |_| {}), Err(ScanError::Param(_))));

    // 2. Decodable flag set but unknown scanner_type must be rejected on F-135+.
    let mut unknown = Eeprom { decodable: true, scanner_type: 9999, ..Default::default() };
    assert!(matches!(session::setup_session(&mut sim_plus(), unknown.clone(), 16, false, T, &mut |_| {}), Err(ScanError::Param(_))));

    // 3. F-135 EEPROM on F-135+ hardware must be rejected.
    unknown.scanner_type = TYPE_F135;
    assert!(matches!(session::setup_session(&mut sim_plus(), unknown, 16, false, T, &mut |_| {}), Err(ScanError::Param(_))));

    // 4. Bootloader PIC answering Present refuses driving.
    let plus_eeprom = Eeprom { decodable: true, scanner_type: TYPE_F135_PLUS, ..Default::default() };
    let mut sim_boot = Sim::default(); // 0x46 defaults to status 0 (Present)
    assert!(matches!(session::setup_session(&mut sim_boot, plus_eeprom.clone(), 16, false, T, &mut |_| {}), Err(ScanError::Proto(_))));

    let mut sim_boot2 = Sim::default();
    sim_boot2.queue_status(4, 0x46, &[1]); // 0x26 defaults to status 0 (Present)
    assert!(matches!(session::setup_session(&mut sim_boot2, plus_eeprom.clone(), 16, false, T, &mut |_| {}), Err(ScanError::Proto(_))));

    // 5. Healthy F-135+ with matching EEPROM succeeds.
    assert!(session::setup_session(&mut sim_plus(), plus_eeprom, 16, false, T, &mut |_| {}).is_ok());
}

#[test]
fn wait_lamp_and_calib_cancel_promptly_on_stop() {
    use pakon_proto::eeprom::{Eeprom, TYPE_F135};
    use pakon_proto::lightcal::Film;
    use pakon_scan::{calib, session::Session};
    use std::sync::atomic::AtomicBool;

    let mut sim = Sim::default();
    let stop = AtomicBool::new(true);
    let r = cmd::wait_lamp_with_stop(&mut sim, 0x20, 0x24, T, Duration::from_secs(300), false, &stop, &mut |_, _| {});
    assert!(matches!(r, Err(ScanError::Proto(_))));
    assert!(sim.sent.is_empty());

    let sess = Session {
        eeprom: Eeprom { decodable: true, scanner_type: TYPE_F135, ..Default::default() },
        st: f135_state(),
        mode: setup::scan_mode(setup::Model::F135, 16, true, 43).unwrap(),
        base: 16,
    };
    let r = calib::light_cal_run_with_stop(&mut sim, &sess, T, Film::C41, true, None, &stop, &mut |_| {});
    assert!(matches!(r, Err(ScanError::Proto(_))));
}

#[derive(Default)]
struct DisconnectLink {
    recv_err: Option<ScanError>,
    event_err: Option<ScanError>,
    recv_calls: usize,
    event_calls: usize,
    stream_starts: usize,
    stream_stops: usize,
    streaming: bool,
}

impl Link for DisconnectLink {
    fn send_cmd(&mut self, wire: &[u8], _: Duration) -> Result<usize, ScanError> {
        self.event_calls += 1;
        if let Some(e) = &self.event_err {
            return Err(e.clone());
        }
        Ok(wire.len())
    }
    fn recv_cmd(&mut self, buf: &mut [u8], _: Duration) -> Result<usize, ScanError> {
        if let Some(e) = &self.event_err {
            return Err(e.clone());
        }
        buf[..4].copy_from_slice(&[3, 2, 0x10, 0]);
        Ok(4)
    }
    fn recv_image(&mut self, _: &mut [u8], _: Duration) -> Result<usize, ScanError> {
        self.recv_calls += 1;
        Err(self.recv_err.clone().unwrap_or(ScanError::Timeout))
    }
    fn control(&mut self, _: &pakon_usb::device::Control, _: Duration) -> Result<Vec<u8>, ScanError> {
        Ok(vec![])
    }
    fn start_image_stream(&mut self, _chunk: usize, _depth: usize) -> Result<(), ScanError> {
        if self.streaming {
            self.stream_stops += 1;
        }
        self.stream_starts += 1;
        self.streaming = true;
        Ok(())
    }
    fn stop_image_stream(&mut self) {
        if self.streaming {
            self.stream_stops += 1;
            self.streaming = false;
        }
    }
}

#[test]
fn scan_loop_breaks_on_no_device_and_event_errors() {
    use pakon_scan::scan::{self, WHITE_FRAC_CODE_PCT, WHITE_THRESH_CODE};
    use std::sync::atomic::AtomicBool;
    let stop = AtomicBool::new(false);
    let st = f135_state();

    // 1. NoDevice on recv_image breaks immediately on read 1.
    let mut link = DisconnectLink { recv_err: Some(ScanError::NoDevice), ..Default::default() };
    let s = scan::scan_loop(&mut link, &st, &mut Vec::new(), 4096, T, 0, (WHITE_THRESH_CODE, WHITE_FRAC_CODE_PCT), &stop, &mut pakon_proto::dx::Roll::new(), None, &mut |_| {}).unwrap();
    assert_eq!(link.recv_calls, 1);
    assert_eq!(s.errors, 1);
    assert_eq!((link.stream_starts, link.stream_stops, link.streaming), (1, 1, false));

    // 2. NoDevice on service_events breaks immediately on call 1.
    let mut link = DisconnectLink { recv_err: Some(ScanError::Timeout), event_err: Some(ScanError::NoDevice), ..Default::default() };
    let s = scan::scan_loop(&mut link, &st, &mut Vec::new(), 4096, T, 0, (WHITE_THRESH_CODE, WHITE_FRAC_CODE_PCT), &stop, &mut pakon_proto::dx::Roll::new(), None, &mut |_| {}).unwrap();
    assert_eq!(link.event_calls, 1);
    assert_eq!(s.errors, 1);
    assert_eq!((link.stream_starts, link.stream_stops, link.streaming), (1, 1, false));

    // 3. Repeated non-NoDevice service_events error does not spin infinitely: exits after LOAD_WAIT (24).
    let mut link = DisconnectLink { recv_err: Some(ScanError::Timeout), event_err: Some(ScanError::Status(9)), ..Default::default() };
    let s = scan::scan_loop(&mut link, &st, &mut Vec::new(), 4096, T, 0, (WHITE_THRESH_CODE, WHITE_FRAC_CODE_PCT), &stop, &mut pakon_proto::dx::Roll::new(), None, &mut |_| {}).unwrap();
    assert_eq!(link.recv_calls, 24);
    assert_eq!(s.errors, 24);
    assert_eq!((link.stream_starts, link.stream_stops, link.streaming), (1, 1, false));
}

struct FailWriter {
    fail_after_writes: usize,
    writes: usize,
    fail_flush: bool,
    written: Vec<u8>,
}

impl std::io::Write for FailWriter {
    fn write(&mut self, buf: &[u8]) -> std::io::Result<usize> {
        self.writes += 1;
        if self.writes > self.fail_after_writes {
            return Err(std::io::Error::new(std::io::ErrorKind::StorageFull, "disk full"));
        }
        self.written.extend_from_slice(buf);
        Ok(buf.len())
    }
    fn flush(&mut self) -> std::io::Result<()> {
        if self.fail_flush {
            Err(std::io::Error::new(std::io::ErrorKind::StorageFull, "flush failed"))
        } else {
            Ok(())
        }
    }
}

#[test]
fn scan_loop_and_replay_propagate_write_and_flush_errors() {
    use pakon_proto::script::Line;
    use pakon_scan::{replay, scan::{self, WHITE_FRAC_CODE_PCT, WHITE_THRESH_CODE}};
    use std::sync::atomic::AtomicBool;

    let stop = AtomicBool::new(false);
    let st = f135_state();

    // scan_loop write error
    let mut sim = Sim::default();
    sim.images.extend((0..5).map(|_| image_chunk(15000)));
    let mut w = FailWriter { fail_after_writes: 1, writes: 0, fail_flush: false, written: Vec::new() };
    let r = scan::scan_loop(&mut sim, &st, &mut w, pakon_scan::calib::CHUNK / 5, T, 0, (WHITE_THRESH_CODE, WHITE_FRAC_CODE_PCT), &stop, &mut pakon_proto::dx::Roll::new(), None, &mut |_| {});
    assert!(matches!(r, Err(ScanError::Usb(_))));
    assert_eq!(sim.images.len(), 3, "breaks immediately on write error");
    assert_eq!((sim.stream_starts, sim.stream_stops, sim.streaming), (1, 1, false));

    // scan_loop flush error
    let mut sim = Sim::default();
    sim.images.extend((0..2).map(|_| image_chunk(15000)));
    sim.images.extend((0..24).map(|_| image_chunk(60000)));
    let mut w = FailWriter { fail_after_writes: 100, writes: 0, fail_flush: true, written: Vec::new() };
    let r = scan::scan_loop(&mut sim, &st, &mut w, pakon_scan::calib::CHUNK / 5, T, 0, (WHITE_THRESH_CODE, WHITE_FRAC_CODE_PCT), &stop, &mut pakon_proto::dx::Roll::new(), None, &mut |_| {});
    assert!(matches!(r, Err(ScanError::Usb(_))));
    assert_eq!((sim.stream_starts, sim.stream_stops, sim.streaming), (1, 1, false));

    // replay_scan write error runs teardown and returns Err
    let mut sim = Sim::default();
    sim.images.extend((0..3).map(|_| image_chunk(15000)));
    let lines = vec![
        Line::Out(vec![4, 3, 0x24, 0, 0xA0]),
        Line::Image(pakon_scan::calib::CHUNK),
        Line::Image(pakon_scan::calib::CHUNK),
        Line::Image(pakon_scan::calib::CHUNK),
        Line::Out(vec![4, 3, 0x24, 0, 0xA2]),
    ];
    let mut w = FailWriter { fail_after_writes: 1, writes: 0, fail_flush: false, written: Vec::new() };
    let r = replay::replay_scan(&mut sim, &lines, &mut w, T, false, false, &stop, &mut |_| {});
    assert!(matches!(r, Err(ScanError::Usb(_))));
    assert!(sim.sent.iter().any(|f| f == &[4, 3, 0x24, 0, 0xA2]), "teardown must still run on write error");
    assert_eq!((sim.stream_starts, sim.stream_stops, sim.streaming), (1, 1, false));

    // replay_scan flush error returns Err
    let mut sim = Sim::default();
    sim.images.push_back(image_chunk(15000));
    let lines = vec![Line::Image(pakon_scan::calib::CHUNK)];
    let mut w = FailWriter { fail_after_writes: 100, writes: 0, fail_flush: true, written: Vec::new() };
    let r = replay::replay_scan(&mut sim, &lines, &mut w, T, false, false, &stop, &mut |_| {});
    assert!(matches!(r, Err(ScanError::Usb(_))));
}

#[test]
fn strip_mode_preserves_dark_first_frames_and_whole_dense_strips() {
    use pakon_scan::scan::{self, StripMode, WHITE_FRAC_CODE_PCT, WHITE_THRESH_CODE};
    use std::sync::{atomic::AtomicBool, Arc};

    const CHUNKS_ROW: usize = 5;
    let row = pakon_scan::calib::CHUNK / CHUNKS_ROW;
    let m = StripMode { pitch: 3206, trigger: 0x1234 };
    let chunks = |n: usize| (n * pakon_scan::calib::CHUNK) as u64;

    // 1. Strip 2 starts with 5 dark first frames (2400) before bright film (15000): none dropped.
    let stop = Arc::new(AtomicBool::new(false));
    let mut sim = Sim { stop_when_empty: Some(stop.clone()), ..Default::default() };
    let push = |sim: &mut Sim, n: usize, level: u16| sim.images.extend((0..n).map(|_| image_chunk(level)));
    push(&mut sim, 10, 15000); // strip 1
    push(&mut sim, 30, 60000); // tail + gap
    push(&mut sim, 50, 60000); // waiting
    push(&mut sim, 5, 2400); // strip 2 dark first frames
    push(&mut sim, 10, 15000); // strip 2 bright frames
    push(&mut sim, 30, 60000); // tail
    let mut img = Vec::new();
    let s = scan::scan_loop(&mut sim, &f135_state(), &mut img, row, T, 0, (WHITE_THRESH_CODE, WHITE_FRAC_CODE_PCT), &stop, &mut pakon_proto::dx::Roll::new(), Some(m), &mut |_| {}).unwrap();
    assert_eq!(s.strips.len(), 2);
    assert_eq!(s.written, chunks(34 + 40 + 5 + 10 + 24));
    assert_eq!(s.strips[1].start, 34 * CHUNKS_ROW);
    assert_eq!(s.strips[1].film, (34 + 40 + 5) * CHUNKS_ROW);
    assert_eq!(s.strips[1].end, (34 + 40 + 5 + 10 + 24) * CHUNKS_ROW);

    // 2. Strip 2 is an entire dense/dark strip (20 chunks of 3000, no >8000 samples): recorded & written.
    let stop = Arc::new(AtomicBool::new(false));
    let mut sim = Sim { stop_when_empty: Some(stop.clone()), ..Default::default() };
    push(&mut sim, 10, 15000); // strip 1
    push(&mut sim, 30, 60000); // tail + gap
    push(&mut sim, 50, 60000); // waiting
    push(&mut sim, 20, 3000); // strip 2 wholly dark/dense
    push(&mut sim, 30, 60000); // tail
    let mut img = Vec::new();
    let s = scan::scan_loop(&mut sim, &f135_state(), &mut img, row, T, 0, (WHITE_THRESH_CODE, WHITE_FRAC_CODE_PCT), &stop, &mut pakon_proto::dx::Roll::new(), Some(m), &mut |_| {}).unwrap();
    assert_eq!(s.strips.len(), 2);
    assert_eq!(s.written, chunks(34 + 40 + 20 + 24));
    assert_eq!(s.strips[1].start, 34 * CHUNKS_ROW);
    assert_eq!(s.strips[1].film, (34 + 40) * CHUNKS_ROW);
    assert_eq!(s.strips[1].end, (34 + 40 + 20 + 24) * CHUNKS_ROW);

    // 3. A brief non-white transient (< SUSTAINED_NON_WHITE) between strips must not drop
    //    `waiting` or leak open-gate chunks into the raw.
    let stop = Arc::new(AtomicBool::new(false));
    let mut sim = Sim { stop_when_empty: Some(stop.clone()), ..Default::default() };
    push(&mut sim, 10, 15000); // strip 1
    push(&mut sim, 30, 60000); // tail + gap
    push(&mut sim, 20, 60000); // waiting
    push(&mut sim, 4, 2400); // brief shadow/finger transient
    push(&mut sim, 40, 60000); // back to open gate
    let mut img = Vec::new();
    let s = scan::scan_loop(&mut sim, &f135_state(), &mut img, row, T, 0, (WHITE_THRESH_CODE, WHITE_FRAC_CODE_PCT), &stop, &mut pakon_proto::dx::Roll::new(), Some(m), &mut |_| {}).unwrap();
    assert_eq!(s.strips.len(), 1);
    assert_eq!(s.written, chunks(34));
    assert_eq!((sim.stream_starts, sim.stream_stops, sim.streaming), (1, 1, false));
}

#[test]
fn probe_read_balances_image_stream_on_success_and_error() {
    use pakon_scan::calib;
    use std::sync::atomic::AtomicBool;

    let st = f135_state();
    let stop = AtomicBool::new(false);

    // 1. Normal 40-chunk probe_read starts and stops the image stream cleanly.
    let mut sim = Sim::default();
    sim.images.extend((0..40).map(|_| image_chunk(12000)));
    let samples = calib::probe_read(&mut sim, &st, T, &stop, &mut |_| {}).unwrap();
    assert_eq!(samples.len(), 40 * calib::CHUNK / 2);
    assert_eq!((sim.stream_starts, sim.stream_stops, sim.streaming), (1, 1, false));

    // 2. Timeout / empty read mid-probe stops the image stream via Drop.
    let mut sim = Sim::default();
    sim.images.extend((0..5).map(|_| image_chunk(12000)));
    let r = calib::probe_read(&mut sim, &st, T, &stop, &mut |_| {});
    assert!(matches!(r, Err(ScanError::Timeout)));
    assert_eq!((sim.stream_starts, sim.stream_stops, sim.streaming), (1, 1, false));

    // 3. Stop mid-probe also stops the image stream via Drop.
    let mut sim = Sim::default();
    let stop_now = AtomicBool::new(true);
    let r = calib::probe_read(&mut sim, &st, T, &stop_now, &mut |_| {});
    assert!(matches!(r, Err(ScanError::Proto(_))));
    assert_eq!((sim.stream_starts, sim.stream_stops, sim.streaming), (1, 1, false));
}

#[test]
fn replay_scan_manages_image_stream_lifecycle() {
    use pakon_proto::script::Line;
    use pakon_scan::replay;
    use std::sync::atomic::AtomicBool;

    let stop = AtomicBool::new(false);

    // 1. Motor start starts stream; ResetFifos (0x84 0x02 / 0x8A) stops it before teardown.
    let mut sim = Sim::default();
    sim.images.extend((0..2).map(|_| image_chunk(15000)));
    let lines = vec![
        Line::Out(vec![4, 3, 0x24, 0, 0xA0]),
        Line::Image(pakon_scan::calib::CHUNK),
        Line::Image(pakon_scan::calib::CHUNK),
        Line::Out(vec![2, 4, 0x10, 1, 0x84, 0x02]),
        Line::Out(vec![4, 3, 0x20, 0, 0x8A]),
    ];
    let mut img = Vec::new();
    let st = replay::replay_scan(&mut sim, &lines, &mut img, T, false, false, &stop, &mut |_| {}).unwrap();
    assert_eq!(st.reads, 2);
    assert_eq!((sim.stream_starts, sim.stream_stops, sim.streaming), (1, 1, false));

    // 2. Drain mode starts and stops stream cleanly when script has no motor start.
    let mut sim = Sim::default();
    sim.images.push_back(image_chunk(15000));
    let lines = vec![Line::Out(vec![4, 3, 0x20, 0, 0x85])];
    let mut img = Vec::new();
    let st = replay::replay_scan(&mut sim, &lines, &mut img, T, false, true, &stop, &mut |_| {}).unwrap();
    assert_eq!(st.bytes, pakon_scan::calib::CHUNK as u64);
    assert_eq!((sim.stream_starts, sim.stream_stops, sim.streaming), (1, 1, false));
}

#[test]
fn live_tap_skips_held_open_gate_and_receives_lead_plus_film_in_order() {
    use pakon_proto::script::Line;
    use pakon_scan::{replay, scan::{self, LiveTap, WHITE_FRAC_CODE_PCT, WHITE_THRESH_CODE}};
    use std::sync::{atomic::AtomicBool, Arc};

    struct RecordTap {
        bytes: Vec<u8>,
        pushes: usize,
    }
    impl LiveTap for RecordTap {
        fn push(&mut self, b: &[u8]) {
            self.bytes.extend_from_slice(b);
            self.pushes += 1;
        }
    }

    let chunk = pakon_scan::calib::CHUNK;
    let row = chunk / 5; // 5 rows/chunk; LEAD_ROWS = 200 -> 40 chunks

    // 1. Only open-gate chunks before stop: LiveTap receives zero bytes.
    let stop = Arc::new(AtomicBool::new(false));
    let mut sim = Sim { stop_when_empty: Some(stop.clone()), ..Default::default() };
    sim.images.extend((0..100).map(|_| image_chunk(60000)));
    let mut tap = RecordTap { bytes: Vec::new(), pushes: 0 };
    let mut img = Vec::new();
    let s = scan::scan_loop_with_tap(&mut sim, &f135_state(), &mut img, row, T, 0, (WHITE_THRESH_CODE, WHITE_FRAC_CODE_PCT), &stop, &mut pakon_proto::dx::Roll::new(), None, &mut tap, &mut |_| {}).unwrap();
    assert!(!s.film_seen);
    assert_eq!(tap.pushes, 0);
    assert!(tap.bytes.is_empty());

    // 2. Open gate (300 chunks) followed by distinct film chunks and tail:
    //    LiveTap receives Lead (40 chunks of 60000) + leader + film + tail in exact order.
    let stop = Arc::new(AtomicBool::new(false));
    let mut sim = Sim { stop_when_empty: Some(stop.clone()), ..Default::default() };
    sim.images.extend((0..300).map(|_| image_chunk(60000)));
    let film_seq: Vec<Vec<u8>> = (0..5).map(|i| image_chunk(12000 + i * 500)).collect();
    sim.images.extend(film_seq.iter().cloned());
    sim.images.extend((0..24).map(|_| image_chunk(60000)));
    let mut tap = RecordTap { bytes: Vec::new(), pushes: 0 };
    let mut img = Vec::new();
    let s = scan::scan_loop_with_tap(&mut sim, &f135_state(), &mut img, row, T, 0, (WHITE_THRESH_CODE, WHITE_FRAC_CODE_PCT), &stop, &mut pakon_proto::dx::Roll::new(), None, &mut tap, &mut |_| {}).unwrap();
    assert!(s.film_seen);
    assert_eq!(tap.bytes, img, "tap bytes must exactly match written Lead + film + tail bytes");
    assert_eq!(tap.bytes.len(), (40 + 5 + 24) * chunk);

    // 3. replay_scan_with_tap: ignores reads before motor start, forwards armed + drain reads.
    let mut sim = Sim::default();
    let cal_chunk = image_chunk(11111);
    let film_chunk = image_chunk(22222);
    let drain_chunk = image_chunk(33333);
    sim.images.push_back(cal_chunk.clone());
    sim.images.push_back(film_chunk.clone());
    sim.images.push_back(drain_chunk.clone());
    let lines = vec![
        Line::Image(chunk),                    // calibration read before motor start
        Line::Out(vec![4, 3, 0x24, 0, 0xA0]),  // motor start
        Line::Image(chunk),                    // armed read
    ];
    let mut tap = RecordTap { bytes: Vec::new(), pushes: 0 };
    let mut img = Vec::new();
    replay::replay_scan_with_tap(&mut sim, &lines, &mut img, T, false, true, &AtomicBool::new(false), &mut tap, &mut |_| {}).unwrap();
    let mut expected = Vec::new();
    expected.extend_from_slice(&film_chunk);
    expected.extend_from_slice(&drain_chunk);
    assert_eq!(tap.bytes, expected);
}

#[test]
fn eject_tail_and_flashing_panel_leds() {
    use pakon_proto::eeprom::{BaseValues, Eeprom, TYPE_F135_PLUS};
    use pakon_proto::setup::{self, Seq, PANEL_EJECTING, PANEL_SCANNING, PANEL_WAIT_FILM};
    use pakon_scan::transport::{self, TransportEnd};
    use std::sync::atomic::AtomicBool;

    // Blinking panel words match OEM captures (docs/REGISTERS.md)
    assert_eq!(PANEL_WAIT_FILM, 0x0295);
    assert_eq!(PANEL_SCANNING, 0x0215);
    assert_eq!(PANEL_EJECTING, 0x0217);

    // eject_tail_with on F-135+: sets PANEL_EJECTING, engages motor + acquire, stops cleanly via teardown
    let mut seq = Seq::new();
    let st = setup::init(&mut seq, 0x40, 0x44, setup::LED_PERIOD_F135_PLUS);
    let mut eeprom = Eeprom::default();
    eeprom.decodable = true;
    eeprom.scanner_type = TYPE_F135_PLUS;
    eeprom.base[0] = BaseValues { offset: 19, motor_speed: 25865, motor_speed_ir: 19382 };

    let mut sim = Sim::default();
    // Simulate exit sensor covered (80) for 2 polls, then clear (240) until StripOut
    let q = sim.replies.entry((PacketType::Read as u8, 0x40)).or_default();
    for _ in 0..2 {
        q.push_back(vec![1, 6, 0x40, 0x88, 240, 240, 80, 80]);
    }
    for _ in 0..40 {
        q.push_back(vec![1, 6, 0x40, 0x88, 240, 240, 240, 240]);
    }
    let stop = AtomicBool::new(false);
    let end = transport::eject_tail_with(
        &mut sim,
        &st,
        &eeprom,
        T,
        Duration::from_millis(5),
        Duration::from_millis(200),
        Duration::from_millis(1),
        &stop,
        &mut |_| {},
    )
    .unwrap();
    assert_eq!(end, TransportEnd::StripOut);
    // Panel eject word (0x0217 = 17 02) written, motor start (0xA0), and motor stop (0xA2) sent
    assert!(sim.sent.iter().any(|w| w.as_slice() == [2, 6, 0x44, 3, 0x82, 0x09, 0x17, 0x02]));
    assert!(sim.sent.iter().any(|w| w.as_slice() == [4, 3, 0x44, 0, 0xA0]));
    assert!(sim.sent.iter().any(|w| w.as_slice() == [4, 3, 0x44, 0, 0xA2]));

    // Stop flag ends eject immediately and still stops the motor
    let mut sim = Sim::default();
    let stop = AtomicBool::new(true);
    let end = transport::eject_tail_with(
        &mut sim,
        &st,
        &eeprom,
        T,
        Duration::from_secs(5),
        Duration::from_secs(10),
        Duration::from_millis(10),
        &stop,
        &mut |_| {},
    )
    .unwrap();
    assert_eq!(end, TransportEnd::Stopped);
    assert!(sim.sent.iter().any(|w| w.as_slice() == [4, 3, 0x44, 0, 0xA2]));
}
