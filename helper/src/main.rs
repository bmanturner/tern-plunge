fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    std::process::exit(plunge_helper::app::main_with_args(&args));
}
