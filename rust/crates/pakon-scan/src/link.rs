//! The scanner as the command layer sees it: frames out, replies in, image
//! bytes in, control transfers. [`pakon_usb::Device`] is the real one; tests
//! use a simulated scanner.

use std::time::Duration;

use pakon_usb::device::{Control, EP_CMD_IN, EP_CMD_OUT, EP_IMAGE_IN};

use crate::ScanError;

pub trait Link {
    /// Write one command frame on EP1 OUT; returns the bytes sent.
    fn send_cmd(&mut self, wire: &[u8], timeout: Duration) -> Result<usize, ScanError>;
    /// Read one reply from EP1 IN.
    fn recv_cmd(&mut self, buf: &mut [u8], timeout: Duration) -> Result<usize, ScanError>;
    /// Read image bytes from EP 0x86.
    fn recv_image(&mut self, buf: &mut [u8], timeout: Duration) -> Result<usize, ScanError>;
    /// An EP0 control transfer; IN returns up to `length` bytes.
    fn control(&mut self, x: &Control, timeout: Duration) -> Result<Vec<u8>, ScanError>;
    /// Start multi-URB streaming on EP 0x86.
    fn start_image_stream(&mut self, _chunk: usize, _depth: usize) -> Result<(), ScanError> {
        Ok(())
    }
    /// Stop multi-URB streaming on EP 0x86 and drain pending URBs.
    fn stop_image_stream(&mut self) {}
}

/// RAII guard for an active multi-URB image stream on [`Link`]. Stops and
/// drains the stream on [`ImageStream::stop`] or drop (including error/panic).
pub struct ImageStream<'a> {
    pub link: &'a mut dyn Link,
    armed: bool,
}

impl<'a> ImageStream<'a> {
    pub fn start(link: &'a mut dyn Link, chunk: usize, depth: usize) -> Result<Self, ScanError> {
        link.start_image_stream(chunk, depth)?;
        Ok(Self { link, armed: true })
    }

    pub fn stop(mut self) {
        if self.armed {
            self.armed = false;
            self.link.stop_image_stream();
        }
    }
}

impl Drop for ImageStream<'_> {
    fn drop(&mut self) {
        if self.armed {
            self.armed = false;
            self.link.stop_image_stream();
        }
    }
}

impl Link for pakon_usb::Device {
    fn send_cmd(&mut self, wire: &[u8], timeout: Duration) -> Result<usize, ScanError> {
        Ok(self.send(EP_CMD_OUT, wire, timeout)?)
    }
    fn recv_cmd(&mut self, buf: &mut [u8], timeout: Duration) -> Result<usize, ScanError> {
        Ok(self.recv(EP_CMD_IN, buf, timeout)?)
    }
    fn recv_image(&mut self, buf: &mut [u8], timeout: Duration) -> Result<usize, ScanError> {
        Ok(self.recv(EP_IMAGE_IN, buf, timeout)?)
    }
    fn control(&mut self, x: &Control, timeout: Duration) -> Result<Vec<u8>, ScanError> {
        Ok(pakon_usb::Device::control(self, x, timeout)?)
    }
    fn start_image_stream(&mut self, chunk: usize, depth: usize) -> Result<(), ScanError> {
        Ok(pakon_usb::Device::start_image_stream(self, chunk, depth)?)
    }
    fn stop_image_stream(&mut self) {
        pakon_usb::Device::stop_image_stream(self);
    }
}
