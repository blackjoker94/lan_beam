use std::net::UdpSocket;
use std::sync::Arc;
use std::time::Duration;

use lanbeam_hub_lib::core::network::nic_enumerator::{NetworkInterfaceEndpoint, NicEnumerator};
use lanbeam_hub_lib::core::network::wol::{UdpWolService, WolMagicPacket, WolService};

struct FakeNicEnumerator;
impl NicEnumerator for FakeNicEnumerator {
    fn active_ipv4_endpoints(&self) -> Vec<NetworkInterfaceEndpoint> {
        Vec::new()
    }
}

#[test]
fn normalizes_valid_macs_and_rejects_invalid_ones() {
    assert_eq!(
        WolMagicPacket::normalize_mac("a4-bb-6d-11-22-33").as_deref(),
        Some("A4:BB:6D:11:22:33")
    );
    assert_eq!(
        WolMagicPacket::normalize_mac("a4bb6d112233").as_deref(),
        Some("A4:BB:6D:11:22:33")
    );
    assert_eq!(
        WolMagicPacket::normalize_mac("  A4:bb:6D:11:22:33  ").as_deref(),
        Some("A4:BB:6D:11:22:33")
    );

    for bad in [
        "",
        "00:00:00:00:00:00",
        "FF:FF:FF:FF:FF:FF",
        "ZZ:11:22:33:44:55",
        "11:22:33",
    ] {
        assert!(WolMagicPacket::normalize_mac(bad).is_none(), "bad={bad:?}");
    }
}

#[test]
fn builds_exact_102_byte_magic_packet() {
    let packet = WolMagicPacket::build_magic_packet("A4:BB:6D:11:22:33").expect("valid packet");
    assert_eq!(packet.len(), 102);
    assert_eq!(&packet[..6], &[0xFF; 6]);
    for rep in 0..16 {
        let start = 6 + rep * 6;
        assert_eq!(
            &packet[start..start + 6],
            &[0xA4, 0xBB, 0x6D, 0x11, 0x22, 0x33]
        );
    }
}

#[test]
fn transmits_exact_102_byte_magic_packet_over_loopback_udp() {
    let receiver = UdpSocket::bind("127.0.0.1:0").expect("bind receiver");
    receiver
        .set_read_timeout(Some(Duration::from_secs(2)))
        .expect("set timeout");
    let port = receiver.local_addr().unwrap().port();

    let svc = UdpWolService::new(Arc::new(FakeNicEnumerator));
    let targets = vec!["127.0.0.1".to_string()];
    let count = svc
        .send_magic_packet("A4:BB:6D:11:22:33", None, port, Some(&targets))
        .expect("send wol");
    assert_eq!(count, 1);

    let mut buf = [0u8; 128];
    let (len, _) = receiver.recv_from(&mut buf).expect("receive wol packet");
    assert_eq!(len, 102);
    assert_eq!(
        &buf[..len],
        &WolMagicPacket::build_magic_packet("A4:BB:6D:11:22:33").unwrap()[..]
    );
}
