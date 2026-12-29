//! Linux's decoders and encoders, through the `ffmpeg` and `ffprobe` programs.
//! Both executables must be available through PATH; no FFmpeg headers are needed to build.

use crate::audio::{Pcm, RATE};
use crate::export::Settings;
use crate::video::{Planes, Yuv};
use serde_json::Value;
use std::collections::HashMap;
use std::fs::File;
use std::io::{BufWriter, Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdin, ChildStdout, Command, Stdio};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::SystemTime;

/// `file` as an input argument: never read as an option or a protocol.
fn input(file: &Path) -> std::ffi::OsString {
    let mut s = std::ffi::OsString::from("file:");
    s.push(file);
    s
}

fn ffmpeg() -> Command {
    let mut c = Command::new("ffmpeg");
    c.args(["-hide_banner", "-loglevel", "error", "-nostdin"]);
    c
}

fn ffprobe(file: &Path, args: &[&str]) -> Option<Vec<u8>> {
    let out = Command::new("ffprobe")
        .args(["-v", "error"])
        .args(args)
        .arg(input(file))
        .stderr(Stdio::null())
        .output()
        .ok()?;

    out.status.success().then_some(out.stdout)
}

type Key = (PathBuf, u64, Option<SystemTime>);
type Cache<T> = Mutex<Option<HashMap<Key, Arc<T>>>>;

/// What `read` found for `file`, kept until the file changes: every seek needs it again.
fn cached<T>(cache: &Cache<T>, file: &Path, read: impl FnOnce() -> Option<T>) -> Option<Arc<T>> {
    let meta = std::fs::metadata(file).ok()?;
    let key = (file.to_owned(), meta.len(), meta.modified().ok());
    if let Some(found) = cache
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .get_or_insert_default()
        .get(&key)
    {
        return Some(found.clone());
    }
    let found = Arc::new(read()?);
    cache
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .get_or_insert_default()
        .insert(key, found.clone());
    Some(found)
}

fn info(file: &Path) -> Option<Arc<Value>> {
    static CACHE: Cache<Value> = Mutex::new(None);
    cached(&CACHE, file, || {
        serde_json::from_slice(&ffprobe(
            file,
            &["-show_streams", "-show_format", "-of", "json"],
        )?)
        .ok()
    })
}

/// What to tell the user when FFmpeg's programs cannot be run.
pub fn missing_tools() -> Option<&'static str> {
    let runs = |name| {
        Command::new(name)
            .arg("-version")
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status()
            .is_ok_and(|s| s.success())
    };
    (!runs("ffmpeg") || !runs("ffprobe"))
        .then_some("FFmpeg was not found: install the ffmpeg package")
}

/// The first stream of `kind`; a sound file's cover picture is not a video.
fn stream<'a>(info: &'a Value, kind: &str) -> Option<&'a Value> {
    info["streams"]
        .as_array()?
        .iter()
        .find(|s| s["codec_type"] == kind && s["disposition"]["attached_pic"] != 1)
}

/// ffprobe writes times as strings of seconds.
fn seconds(v: &Value) -> Option<f64> {
    v.as_str()?.parse().ok()
}

/// Clockwise degrees to turn the video for display. ffprobe's side data is anticlockwise.
fn rotation(video: &Value) -> i32 {
    let side = video["side_data_list"]
        .as_array()
        .and_then(|l| l.iter().find_map(|d| d["rotation"].as_f64()));
    let degrees = match side {
        Some(r) => -r,
        None => video["tags"]["rotate"]
            .as_str()
            .and_then(|r| r.parse().ok())
            .unwrap_or(0.0),
    };
    (degrees.round() as i32).rem_euclid(360)
}

/// Every frame's presentation time in µs from the file's start, sorted.
fn times(file: &Path) -> Option<Arc<Vec<i64>>> {
    static CACHE: Cache<Vec<i64>> = Mutex::new(None);
    cached(&CACHE, file, || {
        let start = seconds(&info(file)?["format"]["start_time"]).unwrap_or(0.0);
        let packets = ffprobe(
            file,
            &[
                "-select_streams",
                "V:0",
                "-show_entries",
                "packet=pts_time,flags",
                "-of",
                "csv=p=0",
            ],
        )?;
        let mut all: Vec<i64> = String::from_utf8_lossy(&packets)
            .lines()
            .filter_map(|line| {
                let mut parts = line.split(',');
                let pts: f64 = parts.next()?.parse().ok()?;
                // D: decoded but never shown (cut away by an edit list).
                (!parts.next().unwrap_or("").contains('D'))
                    .then(|| ((pts - start) * 1e6).round() as i64)
            })
            .collect();
        all.sort_unstable();
        Some(all)
    })
}

pub fn frame_times(file: &Path) -> Option<Vec<i64>> {
    times(file).map(|t| t.to_vec())
}

pub fn probe(file: &Path) -> Option<(usize, usize, Option<i64>)> {
    let info = info(file)?;
    let size = match stream(&info, "video") {
        Some(v) => {
            let (w, h) = (
                v["width"].as_u64()? as usize,
                v["height"].as_u64()? as usize,
            );
            if rotation(v) % 180 == 90 {
                (h, w)
            } else {
                (w, h)
            }
        }
        None => stream(&info, "audio").map(|_| (0, 0))?,
    };
    let ms = seconds(&info["format"]["duration"]).map(|s| (s * 1000.0).round() as i64);
    Some((size.0, size.1, ms))
}

/// An ffmpeg that decodes the first video track from one frame on, into a pipe.
pub struct Stream {
    child: Child,
    out: ChildStdout,
    times: Arc<Vec<i64>>,
    /// The index in `times` of the next frame the pipe gives.
    next: usize,
    width: usize,
    height: usize,
    rotation: i32,
    bt709: bool,
    full_range: bool,
    frame: Vec<u8>,
}

impl Drop for Stream {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

impl Stream {
    pub fn open(file: &Path, from: i64) -> Option<Stream> {
        let times = times(file)?;
        let info = info(file)?;
        let v = stream(&info, "video")?;
        let (width, height) = (
            v["width"].as_u64()? as usize,
            v["height"].as_u64()? as usize,
        );
        let jpeg_range = v["pix_fmt"].as_str().is_some_and(|f| f.starts_with("yuvj"));
        let next = times
            .partition_point(|&t| t < from)
            .min(times.len().checked_sub(1)?);
        let mut c = ffmpeg();
        c.arg("-noautorotate");
        if next > 0 {
            // Halfway from the frame before, so rounding cannot drop or add a frame.
            let at = (times[next - 1] + times[next]) as f64 / 2e6;
            c.args(["-ss", &format!("{at:.6}")]);
        }
        c.arg("-i").arg(input(file));
        c.args(["-map", "0:V:0", "-an", "-sn", "-fps_mode", "passthrough"]);
        c.args(["-vf", &format!("scale={width}:{height}")]);
        c.args([
            "-pix_fmt",
            if jpeg_range { "yuvj420p" } else { "yuv420p" },
            "-f",
            "rawvideo",
            "pipe:1",
        ]);
        let mut child = c
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()
            .ok()?;
        let out = child.stdout.take()?;
        let size = width * height + 2 * width.div_ceil(2) * height.div_ceil(2);
        Some(Stream {
            child,
            out,
            times,
            next,
            width,
            height,
            rotation: rotation(v),
            // shortcut: untagged video is taken as BT.601, as on Windows.
            bt709: v["color_space"] == "bt709",
            full_range: jpeg_range || v["color_range"] == "pc",
            frame: vec![0; size],
        })
    }

    /// Decodes on to the frame shown at `pts` µs; the last one when the file ends before it.
    pub fn until(&mut self, pts: i64) -> Option<Planes> {
        let mut got = false;
        let mut buffer = vec![0; self.frame.len()];
        while self.next < self.times.len() {
            if self.out.read_exact(&mut buffer).is_err() {
                break;
            }
            std::mem::swap(&mut self.frame, &mut buffer);
            got = true;
            self.next += 1;
            if self.times[self.next - 1] >= pts {
                break;
            }
        }
        if !got {
            return None;
        }
        let (w, h) = (self.width, self.height);
        let cw = w.div_ceil(2);
        let (y, chroma) = self.frame.split_at(w * h);
        let (u, v) = chroma.split_at(cw * h.div_ceil(2));
        let p = Yuv {
            width: w,
            height: h,
            y,
            y_stride: w,
            u,
            v,
            chroma_stride: cw,
            chroma_step: 1,
            bt709: self.bt709,
            full_range: self.full_range,
        };
        Some(p.planes(self.rotation))
    }
}

/// The rate, channel count and samples of a 16-bit WAV stream. Its chunk sizes are not filled
/// in when written to a pipe, so `data` runs to the end.
fn wav_samples(b: &[u8]) -> Option<(u32, usize, Vec<i16>)> {
    if b.get(0..4)? != b"RIFF" || b.get(8..12)? != b"WAVE" {
        return None;
    }

    let u16_at = |at: usize| Some(u16::from_le_bytes(b.get(at..at + 2)?.try_into().ok()?));

    let u32_at = |at: usize| Some(u32::from_le_bytes(b.get(at..at + 4)?.try_into().ok()?));

    let mut at = 12;
    let mut format = None;

    loop {
        let name = b.get(at..at + 4)?;
        let size = u32_at(at + 4)? as usize;
        let data_start = at.checked_add(8)?;

        if name == b"fmt " {
            if size < 16 {
                return None;
            }

            let encoding = u16_at(data_start)?;
            let channels = u16_at(data_start + 2)? as usize;
            let rate = u32_at(data_start + 4)?;
            let bits = u16_at(data_start + 14)?;

            // FFmpeg uses WAVE_FORMAT_EXTENSIBLE (0xFFFE) for more than two channels or
            // rates above 48 kHz; the real format then starts the GUID at byte 24.
            let pcm = encoding == 1
                || (encoding == 0xFFFE && size >= 40 && u16_at(data_start + 24)? == 1);

            // PCM integer, 16-bit samples only.
            if !pcm || bits != 16 || channels == 0 || rate == 0 {
                return None;
            }

            format = Some((rate, channels));
        } else if name == b"data" {
            let (rate, channels) = format?;

            // FFmpeg may leave the data chunk size unspecified when writing to a pipe.
            let data = b.get(data_start..)?;
            if data.len() % 2 != 0 {
                return None;
            }

            let samples = data
                .chunks_exact(2)
                .map(|s| i16::from_le_bytes([s[0], s[1]]))
                .collect();

            return Some((rate, channels, samples));
        }

        at = data_start.checked_add(size)?;
        if size % 2 != 0 {
            at = at.checked_add(1)?;
        }
    }
}

pub fn pcm(file: &Path) -> Option<Pcm> {
    let out = ffmpeg()
        .arg("-i")
        .arg(input(file))
        .args([
            "-map",
            "0:a:0",
            "-vn",
            "-c:a",
            "pcm_s16le",
            "-f",
            "wav",
            "pipe:1",
        ])
        .stderr(Stdio::null())
        .output()
        .ok()?;
    if !out.status.success() {
        return None;
    }
    let (rate, channels, samples) = wav_samples(&out.stdout)?;
    (!samples.is_empty()).then(|| Pcm::whole(rate, channels, samples))
}

/// The video encoder to use. Some distributions ship FFmpeg without x264.
fn video_codec(hevc: bool) -> Result<&'static str, String> {
    static LIST: OnceLock<String> = OnceLock::new();
    let list = LIST.get_or_init(|| {
        let out = Command::new("ffmpeg")
            .args(["-hide_banner", "-encoders"])
            .output();

        match out {
            Ok(output) if output.status.success() => {
                String::from_utf8_lossy(&output.stdout).into_owned()
            }
            _ => String::new(),
        }
    });
    if list.is_empty() {
        return Err("ffmpeg was not found: install the ffmpeg package".into());
    }
    let wanted: &[&str] = if hevc {
        &["libx265"]
    } else {
        &["libx264", "libopenh264"]
    };
    wanted
        .iter()
        .copied()
        .find(|c| list.split_whitespace().any(|w| w == *c))
        .ok_or_else(|| {
            format!(
                "this FFmpeg has no {} encoder ({})",
                if hevc { "H.265" } else { "H.264" },
                wanted.join(" or ")
            )
        })
}

/// Video is encoded as it comes and the sound kept in a file; `finish` puts the two together.
/// Feeding both to one ffmpeg through two pipes can deadlock.
pub struct Encoder {
    child: Child,
    frames: Option<ChildStdin>,
    sound: BufWriter<File>,
    has_sound: bool,
    path: PathBuf,
    temp_dir: PathBuf,
    video_file: PathBuf,
    sound_file: PathBuf,
    log_file: PathBuf,
    audio_bitrate: i32,
}

pub const SOUND_FIRST: bool = false;

impl Drop for Encoder {
    fn drop(&mut self) {
        self.frames = None;
        let _ = self.child.kill();
        let _ = self.child.wait();
        let _ = std::fs::remove_dir_all(&self.temp_dir);
    }
}

impl Encoder {
    pub fn new(path: &Path, s: &Settings) -> Result<Encoder, String> {
        let codec = video_codec(s.hevc)?;
        let temp_dir = Self::create_temp_dir()?;
        let video_file = temp_dir.join("video.mp4");
        let sound_file = temp_dir.join("audio.pcm");
        let log_file = temp_dir.join("ffmpeg.log");

        let sound = match File::create(&sound_file) {
            Ok(file) => BufWriter::new(file),
            Err(e) => {
                let _ = std::fs::remove_dir_all(&temp_dir);
                return Err(format!("{}: {e}", sound_file.display()));
            }
        };

        let log = match File::create(&log_file) {
            Ok(file) => file,
            Err(e) => {
                let _ = std::fs::remove_dir_all(&temp_dir);
                return Err(format!("{}: {e}", log_file.display()));
            }
        };

        let mut c = ffmpeg();

        c.args(["-y", "-f", "rawvideo", "-pix_fmt", "nv12"]);
        c.args([
            "-video_size",
            &format!("{}x{}", s.width, s.height),
            "-framerate",
            &format!("{}/100", s.fphs),
        ]);
        c.args(["-i", "pipe:0", "-c:v", codec, "-pix_fmt", "yuv420p"]);
        c.args([
            "-b:v",
            &s.video_bitrate.to_string(),
            "-g",
            &(s.fphs / 50).max(1).to_string(),
        ]);
        if codec == "libx264" {
            c.args(["-profile:v", "high"]);
        }
        if s.hevc {
            // hvc1 is the tag Apple's players accept.
            c.args(["-tag:v", "hvc1", "-x265-params", "log-level=error"]);
        }
        // BT.709 limited range, as the frames are.
        c.args([
            "-color_range",
            "tv",
            "-colorspace",
            "bt709",
            "-color_primaries",
            "bt709",
            "-color_trc",
            "bt709",
        ]);
        c.arg(input(&video_file));
        let spawned = c
            .stdin(Stdio::piped())
            .stdout(Stdio::null())
            .stderr(log)
            .spawn();
        let mut child = match spawned {
            Ok(child) => child,
            Err(e) => {
                let _ = std::fs::remove_dir_all(&temp_dir);
                return Err(format!("could not start ffmpeg: {e}"));
            }
        };
        let frames = child.stdin.take();
        Ok(Encoder {
            child,
            frames,
            sound,
            has_sound: false,
            path: path.to_owned(),
            temp_dir,
            video_file,
            sound_file,
            log_file,
            audio_bitrate: s.audio_bitrate,
        })
    }

    fn create_temp_dir() -> Result<PathBuf, String> {
        static NEXT_ID: AtomicU64 = AtomicU64::new(0);

        let base = std::env::temp_dir();

        for _ in 0..100 {
            let id = NEXT_ID.fetch_add(1, Ordering::Relaxed);
            let dir = base.join(format!("motive-export-{}-{id}", std::process::id()));

            match std::fs::create_dir(&dir) {
                Ok(()) => return Ok(dir),
                Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => continue,
                Err(e) => return Err(format!("could not create temporary export directory: {e}")),
            }
        }

        Err("could not allocate a unique temporary export directory".into())
    }

    fn failed(&self) -> String {
        let log = std::fs::read_to_string(&self.log_file).unwrap_or_default();
        format!(
            "the encoder stopped: {}",
            log.lines().last().unwrap_or("ffmpeg gave no reason")
        )
    }

    pub fn video(&mut self, nv12: &[u8]) -> Result<(), String> {
        let written = self
            .frames
            .as_mut()
            .ok_or("the encoder is closed")?
            .write_all(nv12);
        written.map_err(|_| {
            let _ = self.child.wait();
            self.failed()
        })
    }

    pub fn audio(&mut self, samples: &[i16]) -> Result<(), String> {
        self.has_sound |= !samples.is_empty();
        self.sound
            .write_all(bytemuck::cast_slice(samples))
            .map_err(|e| format!("could not keep the sound: {e}"))
    }

    pub fn finish(mut self) -> Result<(), String> {
        // Closing the pipe ends the video.
        self.frames = None;
        if !self.child.wait().map_err(|e| e.to_string())?.success() {
            return Err(self.failed());
        }
        self.sound
            .flush()
            .map_err(|e| format!("could not keep the sound: {e}"))?;
        let mut c = ffmpeg();
        c.args(["-y", "-i"]).arg(input(&self.video_file));
        if self.has_sound {
            c.args(["-f", "s16le", "-ar", &RATE.to_string(), "-ac", "2", "-i"])
                .arg(input(&self.sound_file));
            c.args([
                "-map",
                "0:v:0",
                "-map",
                "1:a:0",
                "-c:a",
                "aac",
                "-b:a",
                &self.audio_bitrate.to_string(),
            ]);
        }
        c.args(["-c:v", "copy", "-movflags", "+faststart", "-f", "mp4"])
            .arg(input(&self.path));
        let out = c.output().map_err(|e| e.to_string())?;
        if out.status.success() {
            Ok(())
        } else {
            Err(format!(
                "could not finish the video: {}",
                String::from_utf8_lossy(&out.stderr).trim()
            ))
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_surround_and_high_rate_sound() {
        let dir = std::env::temp_dir().join(format!("am-pcm-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        for (channels, rate) in [(2, 44_100), (6, 48_000), (2, 96_000)] {
            let file = dir.join("s.wav");
            let ok = ffmpeg()
                .args(["-y", "-f", "lavfi", "-i", &format!("sine=d=1:r={rate}")])
                .args(["-ac", &channels.to_string()])
                .arg(input(&file))
                .status()
                .unwrap();
            assert!(ok.success());
            let p = pcm(&file).unwrap();
            assert_eq!((p.channels, p.rate), (channels, rate));
        }
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
