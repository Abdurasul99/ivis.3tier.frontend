// Object type codes of spec 261217 (3Tier 데이터 수집 명세서_261217: vehicle field 29, infra field 10).
// Every sender passes the Autoware ObjectClassification number as it is:
//   0 미확인 · 1 승용차 · 2 트럭 · 3 버스 · 4 트레일러 · 5 이륜차 · 6 자전거 · 7 보행자 · 8–255 정의되지 않음
// (Apollo vehicles send 0/1/3/5/7, CP·BEVFusion infra 1/2/3/4/6/7.)
//
// Up to spec 260427 code 4 was 보행자 and 6/7 did not exist. A sender still on that table sends its
// pedestrians as 4 (ETRI vehicle 60 on 2026-12-11: code 4 objects 0.9 m wide, standing). Such an
// object is far too small to be a trailer, so a code-4 object under 1.5 m in both length and width
// is shown as a pedestrian (7) until that sender moves to code 7.

const int kObjectTypeUnknown = 0;
const int kObjectTypeCar = 1;
const int kObjectTypeTruck = 2;
const int kObjectTypeBus = 3;
const int kObjectTypeTrailer = 4;
const int kObjectTypeTwoWheeler = 5;
const int kObjectTypeBicycle = 6;
const int kObjectTypePedestrian = 7;

/// Highest code the spec defines; 8–255 are not defined.
const int kObjectTypeMax = 7;

/// A code-4 object smaller than this in both length and width (mm) is an old-table pedestrian.
const double kOldTablePedestrianMaxMm = 1500;

/// The code to show for an object: the code as sent, except that an old-table pedestrian (code 4
/// under 1.5 × 1.5 m) becomes 7. Sizes in mm, as the API returns them; an unknown or zero size
/// keeps the code.
int objectTypeCode(int? code, {num? widthMm, num? depthMm}) {
  final int value = code ?? kObjectTypeUnknown;
  if (value == kObjectTypeTrailer &&
      widthMm != null &&
      depthMm != null &&
      widthMm > 0 &&
      depthMm > 0 &&
      widthMm < kOldTablePedestrianMaxMm &&
      depthMm < kOldTablePedestrianMaxMm) {
    return kObjectTypePedestrian;
  }
  return value;
}
