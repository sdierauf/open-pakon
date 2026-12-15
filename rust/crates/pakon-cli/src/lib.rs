//! What both binaries share: the stop flag (Ctrl-C, SIGTERM, or a "stop"
//! line on stdin with PAKON_STOP_STDIN, as the web app's Stop button sends
//! on Windows) and line output.

use std::io::{BufRead, Write};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

fn watch_stop_reader<R: BufRead>(mut reader: R, stop: &AtomicBool) {
    let mut line = String::new();
    while reader.read_line(&mut line).is_ok_and(|n| n > 0) {
        if line.starts_with("stop") {
            stop.store(true, Ordering::SeqCst);
        }
        line.clear();
    }
    stop.store(true, Ordering::SeqCst);
}

/// Set by Ctrl-C / SIGTERM / "stop" / stdin EOF (with `PAKON_STOP_STDIN`).
pub fn stop_flag() -> Arc<AtomicBool> {
    let stop = Arc::new(AtomicBool::new(false));
    let s = stop.clone();
    let _ = ctrlc::set_handler(move || {
        s.store(true, Ordering::SeqCst);
    });
    if std::env::var_os("PAKON_STOP_STDIN").is_some() {
        let s = stop.clone();
        std::thread::spawn(move || {
            watch_stop_reader(std::io::stdin().lock(), &s);
        });
    }
    stop
}

/// Print a line and flush (the web app reads the output line by line).
pub fn say(line: &str) {
    let mut o = std::io::stdout().lock();
    let _ = writeln!(o, "{line}");
    let _ = o.flush();
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Cursor;

    #[test]
    fn stop_reader_sets_flag_on_stop_line() {
        let stop = AtomicBool::new(false);
        watch_stop_reader(Cursor::new(b"hello\nstop\n"), &stop);
        assert!(stop.load(Ordering::SeqCst));
    }

    #[test]
    fn stop_reader_sets_flag_on_eof() {
        let stop = AtomicBool::new(false);
        watch_stop_reader(Cursor::new(b""), &stop);
        assert!(stop.load(Ordering::SeqCst));
    }
}
