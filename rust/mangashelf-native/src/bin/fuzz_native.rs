use mangashelf_native::archive::{
    ms_gzip_decode, ms_pb_field, ms_pb_next, ms_zip, ms_zip_entry, ms_zip_extract, ms_zip_limits,
    ms_zip_next, ms_zip_open, MS_OK,
};
use std::env;
use std::fs;
use std::time::Instant;

struct XorShift32(u32);

impl XorShift32 {
    #[inline]
    fn next(&mut self) -> u32 {
        let mut x = self.0;
        x ^= x << 13;
        x ^= x >> 17;
        x ^= x << 5;
        self.0 = x;
        x
    }
}

fn exercise(data: &[u8]) {
    let mut zip = ms_zip::default();
    let mut entry = ms_zip_entry::default();
    let mut output = [0u8; 65536];
    let limits = ms_zip_limits {
        entry_limit: 128,
        entry_bytes_limit: 65536,
        total_bytes_limit: 262_144,
        ratio_limit: 500,
    };
    unsafe {
        if ms_zip_open(data.as_ptr(), data.len(), limits, &mut zip) == MS_OK {
            let mut i = 0u32;
            while i < 128 && ms_zip_next(&mut zip, &mut entry) == MS_OK {
                let _ = ms_zip_extract(&zip, &entry, output.as_mut_ptr(), output.len());
                i += 1;
            }
        }
        let mut offset = 0usize;
        let mut field = ms_pb_field::default();
        let mut i = 0u32;
        while i < 256 && ms_pb_next(data.as_ptr(), data.len(), &mut offset, &mut field) == MS_OK {
            i += 1;
        }
        let mut written = 0usize;
        let _ = ms_gzip_decode(
            data.as_ptr(),
            data.len(),
            output.as_mut_ptr(),
            output.len(),
            &mut written,
        );
    }
}

fn main() {
    let args: Vec<String> = env::args().collect();
    let mut seed = Vec::new();
    if args.len() == 2 {
        let content = fs::read(&args[1]).unwrap_or_else(|_| std::process::exit(2));
        seed = content;
        if seed.len() > 4096 {
            seed.truncate(4096);
        }
        exercise(&seed);
    }

    let start = Instant::now();
    let mut rng = XorShift32(7189);
    let mut bytes = [0u8; 4096];
    for _ in 0..30_000 {
        let size = (rng.next() as usize) % bytes.len();
        for b in &mut bytes[..size] {
            *b = rng.next() as u8;
        }
        exercise(&bytes[..size]);
        if !seed.is_empty() {
            let s = seed.len();
            bytes[..s].copy_from_slice(&seed);
            for _ in 0..4 {
                let idx = (rng.next() as usize) % s;
                bytes[idx] = rng.next() as u8;
            }
            exercise(&bytes[..s]);
        }
    }
    let elapsed_ms = start.elapsed().as_secs_f64() * 1000.0;
    println!(
        "Rust safe fuzz/checks: 30000 random inputs and 30000 seeded mutations completed in {:.2} ms.",
        elapsed_ms
    );
}
