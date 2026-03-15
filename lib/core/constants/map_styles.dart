class MapStyles {
  MapStyles._();

  /// Retro paper-style map for the main map view.
  /// Cream and teal palette inspired by vintage atlases.
  static const retroPaper = '''
[
  {"elementType":"geometry","stylers":[{"color":"#f5f0e0"}]},
  {"elementType":"labels.text.fill","stylers":[{"color":"#48473E"}]},
  {"elementType":"labels.text.stroke","stylers":[{"color":"#f5f0e0"}]},
  {"featureType":"administrative","elementType":"geometry.stroke","stylers":[{"color":"#c9c4b0"}]},
  {"featureType":"administrative.land_parcel","elementType":"labels.text.fill","stylers":[{"color":"#7A7768"}]},
  {"featureType":"landscape.man_made","elementType":"geometry.fill","stylers":[{"color":"#ece7d5"}]},
  {"featureType":"landscape.man_made","elementType":"geometry.stroke","stylers":[{"color":"#d4cfbc"}]},
  {"featureType":"landscape.natural","elementType":"geometry","stylers":[{"color":"#e8e3d0"}]},
  {"featureType":"landscape.natural.terrain","elementType":"geometry","stylers":[{"color":"#ddd8c2"}]},
  {"featureType":"poi","elementType":"geometry","stylers":[{"color":"#e0dbc8"}]},
  {"featureType":"poi","elementType":"labels.text.fill","stylers":[{"color":"#7A7768"}]},
  {"featureType":"poi.park","elementType":"geometry.fill","stylers":[{"color":"#c8d8b8"}]},
  {"featureType":"poi.park","elementType":"labels.text.fill","stylers":[{"color":"#5a7a4a"}]},
  {"featureType":"road","elementType":"geometry","stylers":[{"color":"#faf5e5"}]},
  {"featureType":"road","elementType":"geometry.stroke","stylers":[{"color":"#d4cfbc"}]},
  {"featureType":"road","elementType":"labels.text.fill","stylers":[{"color":"#7A7768"}]},
  {"featureType":"road.highway","elementType":"geometry","stylers":[{"color":"#f0d8a8"}]},
  {"featureType":"road.highway","elementType":"geometry.stroke","stylers":[{"color":"#d4bf8a"}]},
  {"featureType":"road.highway","elementType":"labels.text.fill","stylers":[{"color":"#5c5540"}]},
  {"featureType":"road.arterial","elementType":"geometry","stylers":[{"color":"#f5efd8"}]},
  {"featureType":"transit","elementType":"geometry","stylers":[{"color":"#e0dbc8"}]},
  {"featureType":"transit.station","elementType":"geometry","stylers":[{"color":"#d8d3c0"}]},
  {"featureType":"water","elementType":"geometry","stylers":[{"color":"#b0d4cc"}]},
  {"featureType":"water","elementType":"labels.text.fill","stylers":[{"color":"#138A7D"}]},
  {"featureType":"water","elementType":"geometry.stroke","stylers":[{"color":"#9ac4ba"}]}
]
''';

  /// Dark retro-style for drive mode — moody and navigational
  static const retroDark = '''
[
  {"elementType":"geometry","stylers":[{"color":"#1a1917"}]},
  {"elementType":"labels.text.fill","stylers":[{"color":"#b0a98a"}]},
  {"elementType":"labels.text.stroke","stylers":[{"color":"#1a1917"}]},
  {"featureType":"administrative.country","elementType":"geometry.stroke","stylers":[{"color":"#4d4a3a"}]},
  {"featureType":"administrative.land_parcel","elementType":"labels.text.fill","stylers":[{"color":"#6d6850"}]},
  {"featureType":"administrative.province","elementType":"geometry.stroke","stylers":[{"color":"#4d4a3a"}]},
  {"featureType":"landscape.man_made","elementType":"geometry.stroke","stylers":[{"color":"#3a3828"}]},
  {"featureType":"landscape.natural","elementType":"geometry","stylers":[{"color":"#242318"}]},
  {"featureType":"poi","elementType":"geometry","stylers":[{"color":"#2a2920"}]},
  {"featureType":"poi","elementType":"labels.text.fill","stylers":[{"color":"#7a7560"}]},
  {"featureType":"poi.park","elementType":"geometry.fill","stylers":[{"color":"#1e2a18"}]},
  {"featureType":"poi.park","elementType":"labels.text.fill","stylers":[{"color":"#4a6a3a"}]},
  {"featureType":"road","elementType":"geometry","stylers":[{"color":"#2d2c22"}]},
  {"featureType":"road","elementType":"labels.text.fill","stylers":[{"color":"#8a8470"}]},
  {"featureType":"road","elementType":"labels.text.stroke","stylers":[{"color":"#1a1917"}]},
  {"featureType":"road.highway","elementType":"geometry","stylers":[{"color":"#3a3520"}]},
  {"featureType":"road.highway","elementType":"geometry.stroke","stylers":[{"color":"#4d4830"}]},
  {"featureType":"road.highway","elementType":"labels.text.fill","stylers":[{"color":"#c4b888"}]},
  {"featureType":"transit","elementType":"labels.text.fill","stylers":[{"color":"#7a7560"}]},
  {"featureType":"transit.line","elementType":"geometry.fill","stylers":[{"color":"#2a2920"}]},
  {"featureType":"water","elementType":"geometry","stylers":[{"color":"#0d2a25"}]},
  {"featureType":"water","elementType":"labels.text.fill","stylers":[{"color":"#138A7D"}]}
]
''';
}
