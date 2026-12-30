use lanbeam_hub_lib::core::platform::audio_endpoints_win::{
    classify_audio_endpoint, split_audio_endpoint_name, AudioEndpointCategory,
};
use lanbeam_hub_lib::core::platform::telemetry_win::compute_cpu_percent_from_deltas;

#[test]
fn classifies_audio_endpoint_categories() {
    assert_eq!(
        classify_audio_endpoint("Headphones (WH-1000XM5 Stereo)"),
        AudioEndpointCategory::Headphones
    );
    assert_eq!(
        classify_audio_endpoint("Speakers (Realtek High Definition Audio)"),
        AudioEndpointCategory::Speakers
    );
    assert_eq!(
        classify_audio_endpoint("LG OLED C3 (NVIDIA High Definition Audio)"),
        AudioEndpointCategory::HdmiTv
    );
    assert_eq!(
        classify_audio_endpoint("Bluetooth Device"),
        AudioEndpointCategory::Bluetooth
    );
    assert_eq!(
        classify_audio_endpoint("USB DAC Audio"),
        AudioEndpointCategory::Usb
    );
}

#[test]
fn splits_audio_endpoint_friendly_name() {
    assert_eq!(
        split_audio_endpoint_name("Speakers (Realtek High Definition Audio)"),
        (
            "Speakers".to_string(),
            "Realtek High Definition Audio".to_string()
        )
    );
    assert_eq!(
        split_audio_endpoint_name("HDMI TV"),
        ("HDMI TV".to_string(), String::new())
    );
}

#[test]
fn computes_cpu_percent_from_get_system_times_deltas() {
    assert_eq!(compute_cpu_percent_from_deltas(750, 800, 200), 25);
    assert_eq!(compute_cpu_percent_from_deltas(0, 0, 0), 0);
    assert_eq!(compute_cpu_percent_from_deltas(0, 500, 500), 100);
}
