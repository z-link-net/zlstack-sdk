use zlstack::{zlstack_config_t, ZlstackEngine};

fn main() {
    println!("Initializing zlstack engine...");
    let config = zlstack_config_t::default();
    let engine = ZlstackEngine::init(&config).expect("Failed to initialize zlstack engine");
    println!("Zlstack engine initialized successfully!");

    println!("Runtime state: ready");
    drop(engine);
    println!("Zlstack engine shut down cleanly.");
}
