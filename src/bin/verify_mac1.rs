//! Verify MAC1 key computation

use base64::{engine::general_purpose::STANDARD as BASE64, Engine};
use secureguard_poc::crypto::blake2s;

fn main() {
    println!("=== MAC1 Key Verification ===\n");

    // Peer's public key from config
    let peer_public_b64 = "3p7bfXt9wbTTW2HC7OQ1Nz+DQ8hbeGdNrfx+FG+IK08=";
    let peer_public: [u8; 32] = BASE64.decode(peer_public_b64).unwrap().try_into().unwrap();

    println!("Peer public key: {}", hex::encode(&peer_public));

    // MAC1 label
    let label_mac1 = b"mac1----";
    println!("MAC1 label: {:?}", std::str::from_utf8(label_mac1).unwrap());

    // Compute MAC1 key = HASH(LABEL_MAC1 || peer_public)
    let mac1_key = blake2s::hash_two(label_mac1, &peer_public);
    println!("\nMAC1 key = HASH(label || peer_public):");
    println!("  Full:     {}", hex::encode(&mac1_key));
    println!("  First 8:  {:02x?}", &mac1_key[..8]);

    // This should match what we see in debug output:
    // MAC1 key: [52, c0, a9, 57, 17, f4, 6b, a7]
    println!("\nExpected first 8 bytes from debug: [52, c0, a9, 57, 17, f4, 6b, a7]");
    println!("Match: {}", &mac1_key[..8] == [0x52, 0xc0, 0xa9, 0x57, 0x17, 0xf4, 0x6b, 0xa7]);
}
