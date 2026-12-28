// Minimal Rust smoke test. Needs a toolchain that ships libstd:
//   rustc hello.rs -o hello && ./hello
fn main() {
    let squares: Vec<u64> = (1..=10).map(|n| n * n).collect();
    println!("Rust works, count={} sum={}", squares.len(), squares.iter().sum::<u64>());
}
