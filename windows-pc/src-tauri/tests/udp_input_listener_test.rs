use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Duration;

use lanbeam_hub_lib::core::network::udp_input_listener::UdpInputListener;
use lanbeam_hub_lib::core::protocol::udp_input::{UdpInputDatagram, UdpInputKind};
use tokio::net::UdpSocket;
use tokio_util::sync::CancellationToken;

#[test]
fn udp_datagram_signs_parses_verifies_and_rejects_bad_packets() {
    let pkt = UdpInputDatagram::signed(
        "phone-1",
        "sid-abc",
        "secret-token-123",
        1,
        UdpInputKind::Move,
        14,
        -8,
    );
    let debug_str = format!("{pkt:?}");
    assert!(debug_str.contains("[REDACTED]"));
    assert!(!debug_str.contains("sid-abc"));

    let parsed = UdpInputDatagram::try_parse_bytes(&pkt.to_bytes()).expect("parse valid packet");
    assert_eq!(parsed.dx, 14);
    assert_eq!(parsed.dy, -8);
    assert!(parsed.verify_mac("secret-token-123"));
    assert!(!parsed.verify_mac("wrong-token"));

    assert!(UdpInputDatagram::try_parse_bytes(&[]).is_none());
    assert!(UdpInputDatagram::try_parse_bytes(&vec![b'A'; 600]).is_none());
    assert!(UdpInputDatagram::try_parse_bytes(br#"{"p":"wrong","seq":1}"#).is_none());

    let tampered = format!(
        r#"{{"p":"lanbeam/1","d":"phone-1","sid":"sid-abc","seq":1,"t":"m","dx":99999,"dy":0,"mac":"{}"}}"#,
        pkt.mac
    );
    assert!(UdpInputDatagram::try_parse_bytes(tampered.as_bytes()).is_none());
}

#[tokio::test]
async fn udp_listener_enforces_online_hmac_replay_and_revocation() {
    let online = Arc::new(AtomicBool::new(false));
    let online_check = Arc::clone(&online);
    let cancel = CancellationToken::new();
    let listener = UdpInputListener::new();
    let mut rx = listener.subscribe();

    let port = listener
        .start(
            SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0),
            Arc::new(move |id| id == "phone-1" && online_check.load(Ordering::SeqCst)),
            cancel.clone(),
        )
        .await
        .expect("bind udp listener");
    listener.register_peer_session("phone-1".into(), "sid-1".into(), "good-token".into());

    let client = UdpSocket::bind(("127.0.0.1", 0)).await.unwrap();
    let dest = SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), port);

    // Offline peer dropped.
    let p1 = UdpInputDatagram::signed(
        "phone-1",
        "sid-1",
        "good-token",
        1,
        UdpInputKind::Move,
        3,
        3,
    );
    client.send_to(&p1.to_bytes(), dest).await.unwrap();
    tokio::time::sleep(Duration::from_millis(50)).await;

    // Bring peer online; wrong HMAC dropped.
    online.store(true, Ordering::SeqCst);
    let bad =
        UdpInputDatagram::signed("phone-1", "sid-1", "bad-token", 2, UdpInputKind::Move, 5, 5);
    client.send_to(&bad.to_bytes(), dest).await.unwrap();

    // Valid packet #3 accepted.
    let p3 = UdpInputDatagram::signed(
        "phone-1",
        "sid-1",
        "good-token",
        3,
        UdpInputKind::Move,
        10,
        -4,
    );
    client.send_to(&p3.to_bytes(), dest).await.unwrap();

    // Replay of seq #3 dropped.
    let replay = UdpInputDatagram::signed(
        "phone-1",
        "sid-1",
        "good-token",
        3,
        UdpInputKind::Scroll,
        0,
        2,
    );
    client.send_to(&replay.to_bytes(), dest).await.unwrap();

    // Valid packet #4 accepted.
    let p4 = UdpInputDatagram::signed(
        "phone-1",
        "sid-1",
        "good-token",
        4,
        UdpInputKind::Scroll,
        0,
        2,
    );
    client.send_to(&p4.to_bytes(), dest).await.unwrap();

    let ev1 = tokio::time::timeout(Duration::from_secs(2), rx.recv())
        .await
        .expect("timeout ev1")
        .expect("recv ev1");
    let ev2 = tokio::time::timeout(Duration::from_secs(2), rx.recv())
        .await
        .expect("timeout ev2")
        .expect("recv ev2");
    assert_eq!(ev1.seq, 3);
    assert_eq!(ev1.kind, UdpInputKind::Move);
    assert_eq!(ev1.dx, 10);
    assert_eq!(ev1.dy, -4);
    assert_eq!(ev2.seq, 4);
    assert_eq!(ev2.kind, UdpInputKind::Scroll);
    assert_eq!(ev2.dy, 2);

    // Revoked peer dropped.
    listener.revoke_peer_session("phone-1");
    let p5 = UdpInputDatagram::signed(
        "phone-1",
        "sid-1",
        "good-token",
        5,
        UdpInputKind::Move,
        9,
        9,
    );
    client.send_to(&p5.to_bytes(), dest).await.unwrap();
    let timed_out = tokio::time::timeout(Duration::from_millis(80), rx.recv()).await;
    assert!(timed_out.is_err());

    cancel.cancel();
}
