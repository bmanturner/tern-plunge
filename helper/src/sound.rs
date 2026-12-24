//! Decoding OGG Vorbis and WAV files into memory.

use std::io::Cursor;
use std::path::Path;

/// A decoded sound: interleaved `f32` samples, mono or stereo, at the file's own sample rate.
#[derive(Debug, Clone)]
pub struct Sound {
    pub rate: u32,
    /// 1 or 2.
    pub channels: usize,
    pub data: Vec<f32>,
}

impl Sound {
    /// Builds a sound from interleaved samples. Files with more than two channels keep the first two.
    pub fn from_interleaved(rate: u32, channels: usize, samples: Vec<f32>) -> Result<Sound, String> {
        if rate == 0 {
            return Err("sample rate is 0".into());
        }
        match channels {
            0 => Err("no channels".into()),
            1 | 2 => {
                let mut data = samples;
                data.truncate(data.len() - data.len() % channels);
                Ok(Sound { rate, channels, data })
            }
            n => {
                let data = samples.chunks_exact(n).flat_map(|f| [f[0], f[1]]).collect();
                Ok(Sound { rate, channels: 2, data })
            }
        }
    }

    /// Number of sample frames.
    pub fn frames(&self) -> usize {
        self.data.len() / self.channels
    }

    /// The (left, right) pair of frame `i`; mono plays on both sides. `i` must be `< frames()`.
    #[inline]
    pub fn frame(&self, i: usize) -> (f32, f32) {
        if self.channels == 1 {
            let s = self.data[i];
            (s, s)
        } else {
            (self.data[2 * i], self.data[2 * i + 1])
        }
    }
}

/// Reads and decodes a file. Relative paths resolve against the current directory.
pub fn load(path: &Path) -> Result<Sound, String> {
    let bytes = std::fs::read(path).map_err(|e| format!("{}: {e}", path.display()))?;
    decode(&bytes)
}

/// Decodes WAV (`RIFF`) or OGG Vorbis (`OggS`) bytes, detected by their magic number.
pub fn decode(bytes: &[u8]) -> Result<Sound, String> {
    if bytes.starts_with(b"RIFF") {
        decode_wav(bytes)
    } else if bytes.starts_with(b"OggS") {
        decode_ogg(bytes)
    } else {
        Err("not a WAV or OGG Vorbis file".into())
    }
}

fn decode_wav(bytes: &[u8]) -> Result<Sound, String> {
    let mut reader = hound::WavReader::new(Cursor::new(bytes)).map_err(|e| format!("wav: {e}"))?;
    let spec = reader.spec();
    let samples: Vec<f32> = match spec.sample_format {
        hound::SampleFormat::Float => {
            if spec.bits_per_sample != 32 {
                return Err(format!("wav: unsupported float width {}", spec.bits_per_sample));
            }
            reader.samples::<f32>().collect::<Result<_, _>>().map_err(|e| format!("wav: {e}"))?
        }
        hound::SampleFormat::Int => {
            if spec.bits_per_sample == 0 || spec.bits_per_sample > 32 {
                return Err(format!("wav: unsupported sample width {}", spec.bits_per_sample));
            }
            let scale = 1.0 / (1u64 << (spec.bits_per_sample - 1)) as f32;
            reader
                .samples::<i32>()
                .map(|s| s.map(|v| v as f32 * scale))
                .collect::<Result<_, _>>()
                .map_err(|e| format!("wav: {e}"))?
        }
    };
    Sound::from_interleaved(spec.sample_rate, spec.channels as usize, samples)
}

fn decode_ogg(bytes: &[u8]) -> Result<Sound, String> {
    use lewton::inside_ogg::OggStreamReader;
    use lewton::samples::InterleavedSamples;
    let mut reader = OggStreamReader::new(Cursor::new(bytes)).map_err(|e| format!("ogg: {e}"))?;
    let rate = reader.ident_hdr.audio_sample_rate;
    let channels = reader.ident_hdr.audio_channels as usize;
    let mut samples = Vec::new();
    while let Some(packet) = reader
        .read_dec_packet_generic::<InterleavedSamples<f32>>()
        .map_err(|e| format!("ogg: {e}"))?
    {
        samples.extend_from_slice(&packet.samples);
    }
    Sound::from_interleaved(rate, channels, samples)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_unknown_bytes() {
        assert!(decode(b"hello").is_err());
        assert!(decode(b"RIFF\0\0").is_err());
        assert!(decode(b"OggS garbage").is_err());
    }

    #[test]
    fn keeps_first_two_of_many_channels() {
        let s = Sound::from_interleaved(8000, 3, vec![1.0, 2.0, 3.0, 4.0, 5.0, 6.0]).unwrap();
        assert_eq!(s.channels, 2);
        assert_eq!(s.data, vec![1.0, 2.0, 4.0, 5.0]);
        assert_eq!(s.frames(), 2);
    }
}
