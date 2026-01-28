//! Test with fixed keys to compare with other implementations

use secureguard_poc::crypto::{blake2s, x25519, aead, noise};

fn main() {
    println!("=== Deterministic Handshake Test ===\n");
    
    // Use fixed keys that we can compare with other implementations
    // These are the RFC 7748 test keys - DO NOT use in production
    
    // Initiator (us)
    let initiator_private: [u8; 32] = [
        0x77, 0x07, 0x6d, 0x0a, 0x73, 0x18, 0xa5, 0x7d, 
        0x3c, 0x16, 0xc1, 0x72, 0x51, 0xb2, 0x66, 0x45,
        0xdf, 0x4c, 0x2f, 0x87, 0xeb, 0xc0, 0x99, 0x2a,
        0xb1, 0x77, 0xfb, 0xa5, 0x1d, 0xb9, 0x2c, 0x2a,
    ];
    let initiator_public = x25519::public_key(&initiator_private);
    
    // Responder (server)
    let responder_private: [u8; 32] = [
        0x5d, 0xab, 0x08, 0x7e, 0x62, 0x4a, 0x8a, 0x4b,
        0x79, 0xe1, 0x7f, 0x8b, 0x83, 0x80, 0x0e, 0xe6,
        0x6f, 0x3b, 0xb1, 0x29, 0x26, 0x18, 0xb6, 0xfd,
        0x1c, 0x2f, 0x8b, 0x27, 0xff, 0x88, 0xe0, 0xeb,
    ];
    let responder_public = x25519::public_key(&responder_private);
    
    // Fixed ephemeral (for deterministic output)
    let ephemeral_private: [u8; 32] = [
        0xa5, 0x46, 0xe3, 0x6b, 0xf0, 0x52, 0x7c, 0x9d,
        0x3b, 0x16, 0x15, 0x4b, 0x82, 0x46, 0x5e, 0xdd,
        0x62, 0x14, 0x4c, 0x0a, 0xc1, 0xfc, 0x5a, 0x18,
        0x50, 0x6a, 0x22, 0x44, 0xba, 0x44, 0x9a, 0xc4,
    ];
    let ephemeral_public = x25519::public_key(&ephemeral_private);
    
    println!("Initiator static private: {}", hex::encode(&initiator_private));
    println!("Initiator static public:  {}", hex::encode(&initiator_public));
    println!("Responder static public:  {}", hex::encode(&responder_public));
    println!("Ephemeral private:        {}", hex::encode(&ephemeral_private));
    println!("Ephemeral public:         {}", hex::encode(&ephemeral_public));
    
    // Initialize noise state
    let mut ck = noise::HandshakeState::initial_chain_key();
    let mut hash = blake2s::hash_two(&ck, noise::IDENTIFIER);
    hash = blake2s::hash_two(&hash, &responder_public);
    
    println!("\n=== Initial State ===");
    println!("ck:   {}", hex::encode(&ck));
    println!("hash: {}", hex::encode(&hash));
    
    // e: mix_hash then KDF1
    hash = blake2s::hash_two(&hash, &ephemeral_public);
    ck = blake2s::kdf1(&ck, &ephemeral_public);
    
    println!("\n=== After ephemeral ===");
    println!("ck:   {}", hex::encode(&ck));
    println!("hash: {}", hex::encode(&hash));
    
    // es: DH and KDF2
    let shared_es = x25519::dh(&ephemeral_private, &responder_public);
    println!("DH(e, S_r): {}", hex::encode(&shared_es));
    
    let (new_ck, key_es) = blake2s::kdf2(&ck, &shared_es);
    ck = new_ck;
    
    println!("\n=== After es DH ===");
    println!("ck:  {}", hex::encode(&ck));
    println!("key: {}", hex::encode(&key_es));
    
    // Encrypt static
    let encrypted_static = aead::encrypt(&key_es, 0, &initiator_public, &hash).unwrap();
    println!("\n=== Encrypted static ===");
    println!("ciphertext: {}", hex::encode(&encrypted_static));
    
    // Mix hash
    hash = blake2s::hash_two(&hash, &encrypted_static);
    println!("hash: {}", hex::encode(&hash));
    
    // ss: DH and KDF2
    let shared_ss = x25519::dh(&initiator_private, &responder_public);
    println!("\nDH(S_i, S_r): {}", hex::encode(&shared_ss));
    
    let (new_ck, key_ss) = blake2s::kdf2(&ck, &shared_ss);
    ck = new_ck;
    
    println!("\n=== After ss DH ===");
    println!("ck:  {}", hex::encode(&ck));
    println!("key: {}", hex::encode(&key_ss));
    
    // Encrypt timestamp (use fixed timestamp for determinism)
    let timestamp: [u8; 12] = [0x40, 0x00, 0x00, 0x00, 0x65, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00];
    let encrypted_timestamp = aead::encrypt(&key_ss, 0, &timestamp, &hash).unwrap();
    println!("\n=== Encrypted timestamp ===");
    println!("ciphertext: {}", hex::encode(&encrypted_timestamp));
    
    // MAC1
    let mac1_key = noise::mac1_key(&responder_public);
    println!("\n=== MAC1 ===");
    println!("mac1_key: {}", hex::encode(&mac1_key));
    
    // Build message for MAC1
    let mut msg = [0u8; 116];
    msg[0] = 1; // type
    msg[4..8].copy_from_slice(&0x12345678u32.to_le_bytes());
    msg[8..40].copy_from_slice(&ephemeral_public);
    msg[40..88].copy_from_slice(&encrypted_static);
    msg[88..116].copy_from_slice(&encrypted_timestamp);
    
    let mac1 = blake2s::mac(&mac1_key, &msg);
    println!("mac1: {}", hex::encode(&mac1));
    
    println!("\n=== Final packet (first 116 bytes) ===");
    println!("{}", hex::encode(&msg));
}
