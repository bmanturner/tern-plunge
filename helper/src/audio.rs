//! Live output: runs a `Mixer` inside the default output device's callback (via `cpal`).
//! The stream is created, owned and dropped on its own thread, so it works on platforms where
//! `cpal::Stream` is not `Send`.

use std::sync::mpsc::{self, Receiver, Sender};
use std::thread::{self, JoinHandle};

use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
use cpal::{BufferSize, FromSample, SampleFormat, SizedSample, StreamConfig, SupportedBufferSize};

use crate::mixer::{MixCmd, Mixer};

/// Requested device buffer, in seconds (rounded up to a power of two in frames: 256 at 44.1/48 kHz,
/// about 5 ms). Falls back to the device default if the device refuses it.
const BUFFER_SEC: f32 = 0.005;

/// A running output stream. Dropping it stops the stream and joins its thread.
pub struct Live {
    tx: Sender<MixCmd>,
    stop: Option<Sender<()>>,
    thread: Option<JoinHandle<()>>,
}

type OpenResult = Result<Sender<MixCmd>, (String, Mixer)>;

impl Live {
    /// Opens the default output device and starts mixing. On failure the mixer comes back unchanged.
    pub fn start(mixer: Mixer) -> Result<Live, (String, Mixer)> {
        let fallback = mixer.clone();
        let (res_tx, res_rx) = mpsc::channel::<OpenResult>();
        let (stop_tx, stop_rx) = mpsc::channel::<()>();
        let spawned = thread::Builder::new().name("plunge-audio".into()).spawn(move || match open(mixer) {
            Ok((stream, tx)) => {
                let _ = res_tx.send(Ok(tx));
                // Blocks until `Live` is dropped (the sender goes away).
                let _ = stop_rx.recv();
                let _ = stream.pause();
                drop(stream);
            }
            Err(e) => {
                let _ = res_tx.send(Err(e));
            }
        });
        let thread = match spawned {
            Ok(t) => t,
            Err(e) => return Err((format!("audio thread: {e}"), fallback)),
        };
        match res_rx.recv() {
            Ok(Ok(tx)) => Ok(Live { tx, stop: Some(stop_tx), thread: Some(thread) }),
            Ok(Err(e)) => {
                let _ = thread.join();
                Err(e)
            }
            Err(_) => {
                let _ = thread.join();
                Err(("audio thread failed".into(), fallback))
            }
        }
    }

    pub fn send(&self, cmd: MixCmd) {
        let _ = self.tx.send(cmd);
    }
}

impl Drop for Live {
    fn drop(&mut self) {
        self.stop.take();
        if let Some(t) = self.thread.take() {
            let _ = t.join();
        }
    }
}

fn open(mixer: Mixer) -> Result<(cpal::Stream, Sender<MixCmd>), (String, Mixer)> {
    let host = cpal::default_host();
    let Some(device) = host.default_output_device() else {
        return Err(("audio: no output device".into(), mixer));
    };
    let supported = match device.default_output_config() {
        Ok(c) => c,
        Err(e) => return Err((format!("audio: {e}"), mixer)),
    };
    let rate = supported.sample_rate();
    let channels = supported.channels();
    let format = supported.sample_format();
    let want = ((rate as f32 * BUFFER_SEC).ceil() as u32).next_power_of_two();
    let fixed = match *supported.buffer_size() {
        SupportedBufferSize::Range { min, max } if min <= max => Some(want.max(min).min(max)),
        _ => None,
    };

    let mut last_err = String::from("audio: could not open output stream");
    for buffer_size in [fixed.map(BufferSize::Fixed), Some(BufferSize::Default)].into_iter().flatten() {
        let config = StreamConfig { channels, sample_rate: rate, buffer_size };
        let (tx, rx) = mpsc::channel();
        let mut m = mixer.clone();
        m.set_rate(rate);
        let built = match format {
            SampleFormat::I16 => build::<i16>(&device, config, m, rx),
            SampleFormat::U16 => build::<u16>(&device, config, m, rx),
            SampleFormat::I32 => build::<i32>(&device, config, m, rx),
            _ => build::<f32>(&device, config, m, rx),
        };
        match built {
            Ok(stream) => match stream.play() {
                Ok(()) => return Ok((stream, tx)),
                Err(e) => last_err = format!("audio: {e}"),
            },
            Err(e) => last_err = format!("audio: {e}"),
        }
    }
    Err((last_err, mixer))
}

fn build<T>(
    device: &cpal::Device,
    config: StreamConfig,
    mut mixer: Mixer,
    rx: Receiver<MixCmd>,
) -> Result<cpal::Stream, cpal::Error>
where
    T: SizedSample + FromSample<f32>,
{
    let channels = (config.channels as usize).max(1);
    let mut scratch: Vec<f32> = Vec::with_capacity(8192);
    device.build_output_stream::<T, _, _>(
        config,
        move |data: &mut [T], _: &cpal::OutputCallbackInfo| {
            while let Ok(cmd) = rx.try_recv() {
                mixer.handle(cmd);
            }
            let frames = data.len() / channels;
            scratch.resize(frames * 2, 0.0);
            mixer.render(&mut scratch);
            for (frame, lr) in data.chunks_exact_mut(channels).zip(scratch.chunks_exact(2)) {
                if channels == 1 {
                    frame[0] = T::from_sample_((lr[0] + lr[1]) * 0.5);
                } else {
                    for (c, s) in frame.iter_mut().enumerate() {
                        *s = T::from_sample_(if c < 2 { lr[c] } else { 0.0 });
                    }
                }
            }
        },
        |e| crate::error(&format!("audio: {e}")),
        None,
    )
}
