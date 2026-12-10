// Where the KIAPI infra sensors stand, estimated from their own data (2026-12-09).
//
// The four KIAPI infra have no location in device_registry, so the views used to place them at
// the centre of their objects, which is the middle of the junction they watch. The sites below
// were found from 30 minutes of their objects (84 193 rows, 2026-12-09):
//  - occlusion: an object hidden behind another one (seen from the sensor) is not detected, so
//    from the right point few pairs of objects of one packet lie one behind the other; the
//    point with the fewest such pairs (compared with packets mixed in time) is the sensor;
//  - coverage: the sides of the junction each infra sees agree with the sites;
//  - the NGII HD map: 155 is 2.7 m from a post of the map (the post is used); the others are
//    moved from the estimate to the nearest sidewalk (1 to 4.5 m) so the pole is not drawn on
//    the road.
// A location in device_registry always wins over this table. Simulators may reuse these ids
// elsewhere, so a site is used only when the infra's objects are near it (see
// objects3DInfraSiteFor).

import 'dart:math' as math;

/// An estimated infra site in UTM zone 52N metres.
class Objects3DInfraSite {
  const Objects3DInfraSite(this.easting, this.northing);

  final double easting;
  final double northing;
}

/// Estimated sites of the KIAPI infra by id.
const Map<int, Objects3DInfraSite> kObjects3DInfraSites = <int, Objects3DInfraSite>{
  // south approach of the Guji test junction J1, east sidewalk
  132: Objects3DInfraSite(452050.3, 3949558.4),
  // J1, north-east corner
  133: Objects3DInfraSite(452053.5, 3949626.0),
  // north approach of junction J2, west sidewalk
  135: Objects3DInfraSite(452020.5, 3950152.0),
  // J2, south-west corner (NGII post)
  155: Objects3DInfraSite(452021.71, 3950079.73),
};

/// A site is used only while the centre of the infra's objects is within this distance of it
/// (the sensors see up to about 150 m; a simulator with the same id elsewhere is far away).
const double kObjects3DInfraSiteMaxM = 300.0;

/// The estimated site of [infraId], or null when there is none or when [objectsE]/[objectsN]
/// (the centre of its objects, if known) lie too far from it.
Objects3DInfraSite? objects3DInfraSiteFor(int infraId, {double? objectsE, double? objectsN}) {
  final Objects3DInfraSite? site = kObjects3DInfraSites[infraId];
  if (site == null) return null;
  if (objectsE != null && objectsN != null) {
    final double d = math.sqrt(math.pow(objectsE - site.easting, 2) + math.pow(objectsN - site.northing, 2));
    if (d > kObjects3DInfraSiteMaxM) return null;
  }
  return site;
}
