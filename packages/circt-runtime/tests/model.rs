use circt_runtime::Model;

const REGISTER: &[u8] = include_bytes!("../test/register.rhdp");

#[test]
fn validate_saved_ruby_register() {
    let model = Model::load(REGISTER, None).unwrap();
    assert_eq!(model.name(), "Reg8");
    assert_eq!(model.port_width("clock"), Some(1));
    assert_eq!(model.port_width("q"), Some(8));
    assert_eq!(model.port_width("unknown"), None);
    assert!(Model::load(REGISTER, Some(&[0; 32])).is_err());
    assert!(Model::load(REGISTER, Some(&model.id())).is_ok());
}

#[test]
fn reject_truncation_and_changes_before_execution() {
    for len in 0..REGISTER.len() {
        assert!(Model::load(&REGISTER[..len], None).is_err());
    }
    for i in 0..REGISTER.len() {
        let mut bytes = REGISTER.to_vec();
        bytes[i] ^= 1;
        assert!(Model::load(&bytes, None).is_err(), "byte {i}");
    }
    assert!(Model::load(include_bytes!("../test/register.mlir"), None).is_err());
}
