class Session {
  Session._();
  static final Session instance = Session._();

  String? houseId;
  String? houseNumber;

  void save({required String houseId, required String houseNumber}) {
    this.houseId = houseId;
    this.houseNumber = houseNumber;
  }

  void clear() {
    houseId = null;
    houseNumber = null;
  }
}
