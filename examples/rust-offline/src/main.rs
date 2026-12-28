// Offline Rust build: the only dependency comes from vendor/crates.
fn main() {
    let h = crc32fast::hash(b"arena.libs");
    println!("offline cargo build works, crc32={h:#010x}");
}
