require 'csv'
require 'tmpdir'
require 'json'
require 'rexml/document'
require 'zlib'

module AISketchBridge
  # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
  %i[TAG_DICTIONARY IFC_TAG_SETS IFC_MORE_CLASSES TAG_TREE OLD_TAG_FOLDERS IFC_BIM_FOLDERS COMPACT_SETS TAG_PRESETS LEGACY_PRESET_ALIASES NAME_HEADERS FOLDER_HEADERS COLOR_HEADERS DASH_HEADERS IFC_HEADERS SKIPPED_TAG_NAMES MATERIAL_TILE_MM BUILTIN_TEXTURES].each { |c| remove_const(c) if const_defined?(c, false) }
  # Built-in tag presets authored for AI Sketch Bridge.
  # Structure follows the open IFC4 spatial hierarchy (ISO 16739-1): Site > Building > Storey > Element.
  # Element tags are written DISCIPLINE-ELEMENT[-DETAIL] with the discipline letters and the hyphen of the US National
  # CAD Standard (A architecture, S structure, M mechanical, E electrical, P plumbing, Q equipment, F fire protection, I interiors); material, line and surface tags use the
  # widely shared m_* / edge_* / face_* prefixes so existing section-hatch templates match. Each tag records its IFC4 class in the
  # "ai_sketch_bridge" attribute dictionary (key "ifc_class") so IFC export does not depend on the name.
  # Company or course templates are loaded by the user from their own .xlsx/.csv/.json file and are never bundled.
  TAG_DICTIONARY = 'ai_sketch_bridge'.freeze

  # The tags by subject. The folders they come in are worked out from TAG_TREE below.
  IFC_TAG_SETS = [
    {
      'name' => '00 Annotation',
      'tags' => [
        { 'name' => 'ANNO-GRID', 'rgb' => [150, 60, 180], 'dash' => 'Long-dash dash', 'ifc' => 'IfcGrid' },
        { 'name' => 'ANNO-DIMS', 'rgb' => [60, 90, 200], 'ifc' => 'IfcAnnotation' },
        { 'name' => 'ANNO-TEXT', 'rgb' => [120, 110, 100], 'ifc' => 'IfcAnnotation' },
        { 'name' => 'ANNO-SYMBOL', 'rgb' => [0, 140, 130], 'ifc' => 'IfcAnnotation' },
        { 'name' => 'ANNO-2D', 'rgb' => [90, 160, 150], 'ifc' => 'IfcAnnotation' },
        { 'name' => 'ANNO-SPACE', 'rgb' => [230, 110, 110], 'ifc' => 'IfcSpace' },
        { 'name' => 'ANNO-ZONE', 'rgb' => [40, 110, 150], 'ifc' => 'IfcZone' },
        { 'name' => 'edge_center', 'rgb' => [230, 170, 0], 'dash' => 'Long-dash dash' },
        { 'name' => 'edge_hidden', 'rgb' => [200, 0, 170], 'dash' => 'Short dash' },
        { 'name' => 'PHASE-EXISTING', 'rgb' => [130, 130, 130] },
        { 'name' => 'PHASE-DEMOLISH', 'rgb' => [220, 60, 60], 'dash' => 'Short dash' },
        { 'name' => 'GEOM-PROXY', 'rgb' => [200, 90, 30], 'ifc' => 'IfcBuildingElementProxy' }
      ]
    },
    {
      'name' => '01 Context',
      'tags' => [
        { 'name' => 'CTX-TERRAIN', 'rgb' => [140, 120, 90], 'ifc' => 'IfcGeographicElement' },
        { 'name' => 'CTX-WATER', 'rgb' => [80, 160, 220], 'ifc' => 'IfcGeographicElement' },
        { 'name' => 'CTX-VEGETATION', 'rgb' => [90, 150, 80], 'ifc' => 'IfcGeographicElement' },
        { 'name' => 'CTX-NEIGHBOUR', 'rgb' => [175, 175, 175], 'ifc' => 'IfcBuildingElementProxy' },
        { 'name' => 'CTX-PEOPLE', 'rgb' => [210, 150, 120] },
        { 'name' => 'CTX-VEHICLE', 'rgb' => [110, 120, 140] }
      ]
    },
    {
      'name' => '02 Site',
      'tags' => [
        { 'name' => 'SITE', 'rgb' => [120, 150, 90], 'ifc' => 'IfcSite' },
        { 'name' => 'SITE-BOUNDARY', 'rgb' => [200, 60, 60], 'dash' => 'Long-dash dash', 'ifc' => 'IfcSite' },
        { 'name' => 'SITE-HARDSCAPE', 'rgb' => [165, 160, 150], 'ifc' => 'IfcCivilElement' },
        { 'name' => 'SITE-LANDSCAPE', 'rgb' => [110, 170, 95], 'ifc' => 'IfcGeographicElement' },
        { 'name' => 'BLDG', 'rgb' => [90, 110, 140], 'ifc' => 'IfcBuilding' }
      ]
    },
    {
      'name' => '03 Storeys',
      'tags' => [
        { 'name' => 'LVL-B1', 'rgb' => [100, 100, 115], 'ifc' => 'IfcBuildingStorey' },
        { 'name' => 'LVL-01', 'rgb' => [65, 130, 195], 'ifc' => 'IfcBuildingStorey' },
        { 'name' => 'LVL-MZ', 'rgb' => [75, 140, 200], 'ifc' => 'IfcBuildingStorey' },
        { 'name' => 'LVL-02', 'rgb' => [85, 155, 210], 'ifc' => 'IfcBuildingStorey' },
        { 'name' => 'LVL-03', 'rgb' => [110, 175, 225], 'ifc' => 'IfcBuildingStorey' },
        { 'name' => 'LVL-04', 'rgb' => [142, 196, 228], 'ifc' => 'IfcBuildingStorey' },
        { 'name' => 'LVL-05', 'rgb' => [150, 200, 228], 'ifc' => 'IfcBuildingStorey' },
        { 'name' => 'LVL-06', 'rgb' => [158, 204, 228], 'ifc' => 'IfcBuildingStorey' },
        { 'name' => 'LVL-07', 'rgb' => [166, 208, 228], 'ifc' => 'IfcBuildingStorey' },
        { 'name' => 'LVL-08', 'rgb' => [174, 212, 228], 'ifc' => 'IfcBuildingStorey' },
        { 'name' => 'LVL-09', 'rgb' => [182, 216, 228], 'ifc' => 'IfcBuildingStorey' },
        { 'name' => 'LVL-ATTIC', 'rgb' => [150, 120, 100], 'ifc' => 'IfcBuildingStorey' },
        { 'name' => 'LVL-TOP', 'rgb' => [155, 115, 90], 'ifc' => 'IfcBuildingStorey' },
        { 'name' => 'LVL-ROOF', 'rgb' => [160, 110, 85], 'ifc' => 'IfcBuildingStorey' }
      ]
    },
    {
      'name' => '04 Architecture',
      'tags' => [
        { 'name' => 'A-WALL', 'rgb' => [200, 105, 45], 'ifc' => 'IfcWall' },
        { 'name' => 'A-PLINTH', 'rgb' => [185, 85, 60], 'ifc' => 'IfcWall' },
        { 'name' => 'A-PARTITION', 'rgb' => [215, 150, 95], 'ifc' => 'IfcWall' },
        { 'name' => 'A-OPENING', 'rgb' => [240, 200, 60], 'ifc' => 'IfcOpeningElement' },
        { 'name' => 'A-WALL-CURTAIN', 'rgb' => [95, 180, 220], 'ifc' => 'IfcCurtainWall' },
        { 'name' => 'A-DOOR', 'rgb' => [175, 120, 60], 'ifc' => 'IfcDoor' },
        { 'name' => 'A-WINDOW', 'rgb' => [110, 190, 230], 'ifc' => 'IfcWindow' },
        { 'name' => 'A-ROOF', 'rgb' => [150, 80, 65], 'ifc' => 'IfcRoof' },
        { 'name' => 'A-STAIR', 'rgb' => [160, 130, 95], 'ifc' => 'IfcStair' },
        { 'name' => 'A-RAMP', 'rgb' => [150, 140, 110], 'ifc' => 'IfcRamp' },
        { 'name' => 'A-RAILING', 'rgb' => [120, 120, 130], 'ifc' => 'IfcRailing' },
        { 'name' => 'A-CHIMNEY', 'rgb' => [130, 100, 90], 'ifc' => 'IfcChimney' },
        { 'name' => 'A-ELEVATOR', 'rgb' => [120, 140, 160], 'ifc' => 'IfcTransportElement' },
        { 'name' => 'A-SHADING', 'rgb' => [140, 150, 100], 'ifc' => 'IfcShadingDevice' },
        { 'name' => 'A-FINISH-FLOOR', 'rgb' => [190, 180, 160], 'ifc' => 'IfcCovering' },
        { 'name' => 'A-FINISH-WALL', 'rgb' => [225, 195, 150], 'ifc' => 'IfcCovering' },
        { 'name' => 'A-FINISH-CEILING', 'rgb' => [235, 235, 235], 'ifc' => 'IfcCovering' },
        { 'name' => 'A-FINISH-SKIRTING', 'rgb' => [170, 150, 130], 'ifc' => 'IfcCovering' },
        { 'name' => 'A-FINISH-ROOF', 'rgb' => [165, 90, 75], 'ifc' => 'IfcCovering' },
        { 'name' => 'A-MOULDING', 'rgb' => [210, 205, 190], 'ifc' => 'IfcCovering' },
        { 'name' => 'A-PLANTER', 'rgb' => [120, 150, 100], 'ifc' => 'IfcFurnishingElement' }
      ]
    },
    {
      'name' => '05 Interior',
      'tags' => [
        { 'name' => 'I-FURNITURE', 'rgb' => [165, 115, 70], 'ifc' => 'IfcFurniture' },
        { 'name' => 'I-CABINET', 'rgb' => [180, 130, 80], 'ifc' => 'IfcFurniture' },
        { 'name' => 'I-CABINET-OPEN', 'rgb' => [215, 165, 110], 'ifc' => 'IfcFurniture' },
        { 'name' => 'I-MOLDING', 'rgb' => [200, 160, 110], 'ifc' => 'IfcMember' },
        { 'name' => 'I-SANITARY', 'rgb' => [100, 175, 215], 'ifc' => 'IfcSanitaryTerminal' },
        { 'name' => 'I-APPLIANCE', 'rgb' => [130, 140, 150], 'ifc' => 'IfcElectricAppliance' },
        { 'name' => 'I-LIGHTING', 'rgb' => [240, 200, 80], 'ifc' => 'IfcLightFixture' },
        { 'name' => 'I-DECOR', 'rgb' => [190, 120, 150], 'ifc' => 'IfcFurnishingElement' }
      ]
    },
    {
      'name' => '06 Structure',
      'tags' => [
        { 'name' => 'S-FOOTING', 'rgb' => [110, 110, 110], 'ifc' => 'IfcFooting' },
        { 'name' => 'S-BLINDING', 'rgb' => [215, 205, 150], 'ifc' => 'IfcFooting' },
        { 'name' => 'S-GROUND-BEAM', 'rgb' => [125, 115, 110], 'ifc' => 'IfcFooting' },
        { 'name' => 'S-TANK', 'rgb' => [110, 155, 140], 'ifc' => 'IfcTank' },
        { 'name' => 'S-PIT', 'rgb' => [110, 155, 140], 'ifc' => 'IfcSlab' },
        { 'name' => 'S-PILE', 'rgb' => [95, 95, 95], 'ifc' => 'IfcPile' },
        { 'name' => 'S-COLUMN', 'rgb' => [140, 140, 140], 'ifc' => 'IfcColumn' },
        { 'name' => 'S-BEAM', 'rgb' => [155, 155, 155], 'ifc' => 'IfcBeam' },
        { 'name' => 'S-LINTEL', 'rgb' => [150, 150, 155], 'ifc' => 'IfcBeam' },
        { 'name' => 'S-SLAB', 'rgb' => [175, 175, 175], 'ifc' => 'IfcSlab' },
        { 'name' => 'S-WALL', 'rgb' => [125, 125, 135], 'ifc' => 'IfcWall' },
        { 'name' => 'S-STAIR', 'rgb' => [165, 135, 100], 'ifc' => 'IfcStair' },
        { 'name' => 'S-PLATE', 'rgb' => [140, 150, 165], 'ifc' => 'IfcPlate' },
        { 'name' => 'S-REBAR', 'rgb' => [180, 60, 60], 'ifc' => 'IfcReinforcingBar' }
      ]
    },
    {
      'name' => '07 MEP',
      'tags' => [
        { 'name' => 'M-DUCT', 'rgb' => [80, 160, 120], 'ifc' => 'IfcDuctSegment' },
        { 'name' => 'M-EQUIPMENT', 'rgb' => [60, 140, 100], 'ifc' => 'IfcUnitaryEquipment' },
        { 'name' => 'P-PIPE', 'rgb' => [60, 120, 200], 'ifc' => 'IfcPipeSegment' },
        { 'name' => 'P-DRAIN', 'rgb' => [90, 100, 160], 'ifc' => 'IfcWasteTerminal' },
        { 'name' => 'E-CABLE', 'rgb' => [220, 150, 40], 'ifc' => 'IfcCableSegment' },
        { 'name' => 'E-OUTLET', 'rgb' => [230, 120, 40], 'ifc' => 'IfcOutlet' },
        { 'name' => 'F-SPRINKLER', 'rgb' => [210, 50, 50], 'ifc' => 'IfcFireSuppressionTerminal' }
      ]
    },
    {
      'name' => '08 Materials',
      'tags' => [
        { 'name' => 'm_concrete#1', 'rgb' => [150, 150, 150] },
        { 'name' => 'm_concrete#2', 'rgb' => [190, 190, 190] },
        { 'name' => 'm_brick#1', 'rgb' => [205, 115, 95] },
        { 'name' => 'm_brick#2', 'rgb' => [225, 160, 140] },
        { 'name' => 'm_block', 'rgb' => [200, 195, 185] },
        { 'name' => 'm_plaster', 'rgb' => [225, 220, 210] },
        { 'name' => 'm_screed', 'rgb' => [185, 185, 180] },
        { 'name' => 'm_waterproof', 'rgb' => [60, 90, 140] },
        { 'name' => 'm_insulation', 'rgb' => [225, 200, 130] },
        { 'name' => 'm_ceramic', 'rgb' => [215, 190, 175] },
        { 'name' => 'm_flooring', 'rgb' => [205, 195, 180] },
        { 'name' => 'm_stone', 'rgb' => [210, 210, 205] },
        { 'name' => 'm_wood', 'rgb' => [145, 105, 65] },
        { 'name' => 'm_board', 'rgb' => [190, 160, 120] },
        { 'name' => 'm_gypsum', 'rgb' => [245, 245, 245] },
        { 'name' => 'm_glass', 'rgb' => [130, 210, 255] },
        { 'name' => 'm_metal', 'rgb' => [120, 130, 140] },
        { 'name' => 'm_rhs', 'rgb' => [115, 125, 135] },
        { 'name' => 'm_aluminium', 'rgb' => [175, 180, 190] },
        { 'name' => 'm_frame', 'rgb' => [145, 145, 145] },
        { 'name' => 'm_roofing', 'rgb' => [150, 90, 80] },
        { 'name' => 'm_plastic', 'rgb' => [230, 230, 230] },
        { 'name' => 'm_fabric', 'rgb' => [235, 225, 215] },
        { 'name' => 'm_earth', 'rgb' => [130, 100, 75] },
        { 'name' => 'm_fill', 'rgb' => [180, 165, 145] },
        { 'name' => 'm_sand', 'rgb' => [215, 195, 155] },
        { 'name' => 'm_water', 'rgb' => [75, 165, 225] },
        { 'name' => 'm_sign', 'rgb' => [120, 120, 150] },
        { 'name' => 'm_cladding', 'rgb' => [160, 160, 150] },
        { 'name' => 'm_ceiling', 'rgb' => [235, 235, 230] },
        { 'name' => 'm_others', 'rgb' => [170, 170, 170] }
      ]
    },
    {
      'name' => '09 Line & Surface',
      'tags' => [
        { 'name' => 'edge_heavy', 'rgb' => [0, 0, 200] },
        { 'name' => 'edge_medium', 'rgb' => [240, 110, 0] },
        { 'name' => 'edge_thin', 'rgb' => [240, 70, 0] },
        { 'name' => 'edge_dot', 'rgb' => [150, 0, 220], 'dash' => 'Dot' },
        { 'name' => 'edge_dash', 'rgb' => [0, 150, 130], 'dash' => 'Short dash' },
        { 'name' => 'edge_tiling', 'rgb' => [200, 40, 180] },
        { 'name' => 'face_color_01', 'rgb' => [240, 110, 60] },
        { 'name' => 'face_color_02', 'rgb' => [235, 225, 50] },
        { 'name' => 'face_color_03', 'rgb' => [60, 180, 100] },
        { 'name' => 'face_color_04', 'rgb' => [70, 80, 130] },
        { 'name' => 'face_hatch', 'rgb' => [160, 160, 160] },
        { 'name' => 'face_sand', 'rgb' => [215, 195, 155] },
        { 'name' => 'face_glass', 'rgb' => [170, 215, 235] },
        { 'name' => 'face_grass', 'rgb' => [120, 175, 90] },
        { 'name' => 'face_stone', 'rgb' => [185, 180, 170] },
        { 'name' => 'face_water', 'rgb' => [110, 180, 225] },
        { 'name' => 'face_wood', 'rgb' => [180, 135, 90] },
        { 'name' => 'face_tile_300x300a', 'rgb' => [225, 225, 215] },
        { 'name' => 'face_tile_300x300b', 'rgb' => [215, 215, 205] },
        { 'name' => 'face_tile_300x600a', 'rgb' => [225, 220, 210] },
        { 'name' => 'face_tile_300x600b', 'rgb' => [215, 210, 200] },
        { 'name' => 'face_tile_600x600a', 'rgb' => [230, 228, 220] },
        { 'name' => 'face_tile_600x600b', 'rgb' => [220, 218, 210] },
        { 'name' => 'face_wood_floor_01', 'rgb' => [195, 150, 100] },
        { 'name' => 'face_wood_floor_02', 'rgb' => [180, 135, 90] },
        { 'name' => 'face_wood_floor_03', 'rgb' => [160, 115, 75] },
        { 'name' => 'face_ceiling_01', 'rgb' => [240, 240, 240] },
        { 'name' => 'face_ceiling_02', 'rgb' => [230, 230, 230] },
        { 'name' => 'face_ceiling_03', 'rgb' => [220, 220, 220] }
      ]
    }
  ].freeze

  # The rest of the element classes of IFC4, and the tags of surroundings, phases and references: name and class in turn, - for no class.
  IFC_MORE_CLASSES = {
    '00 Annotation' => [[40, 110, 150], %w[ANNO-ZONE-SPATIAL IfcSpatialZone GEOM-VOID IfcVoidingFeature ANNO-LABEL IfcAnnotation GEOM-HIGHPOLY - GEOM-LOWPOLY - GEOM-3D -
      PHASE-NEW - PHASE-REUSE - PHASE-TEMPORARY - PHASE-INTERNAL - PHASE-EXTERNAL - REF-CAD - REF-IMAGE -]],
    '01 Context' => [[130, 140, 125], %w[
      L-SHRUB IfcGeographicElement L-LAWN IfcGeographicElement L-WALKWAY IfcCivilElement CTX-TOPOGRAPHIC IfcGeographicElement CTX-WATERWAY IfcGeographicElement
      CTX-BOUNDARY - CTX-LANDUSE-1 - CTX-LANDUSE-2 - CTX-ROAD IfcCivilElement CTX-SIDEWALK IfcCivilElement CTX-TRAIL IfcCivilElement CTX-RAILWAY IfcCivilElement
      CTX-BRIDGE IfcCivilElement CTX-TUNNEL IfcCivilElement CTX-DAM IfcCivilElement CTX-MOAT IfcCivilElement CTX-DRAIN IfcCivilElement
      CTX-WATER-SUPPLY IfcCivilElement CTX-WATER-WASTE IfcCivilElement CTX-POWER-SUPPLY IfcCivilElement CTX-TELECOMMUNICATION IfcCivilElement
    ]],
    '02 Site' => [[90, 120, 160], %w[SITE-UTILITY IfcDistributionElement SITE-SETBACK -]],
    '04 Architecture' => [[160, 130, 95], %w[A-STAIR-FLIGHT IfcStairFlight A-RAMP-FLIGHT IfcRampFlight]],
    '05 Interior' => [[175, 125, 80], %w[I-FURNITURE-ELEMENT IfcSystemFurnitureElement]],
    '06 Structure' => [[140, 150, 165], %w[S-MEMBER IfcMember S-REBAR-MESH IfcReinforcingMesh S-TENDON IfcTendon S-TENDON-ANCHOR IfcTendonAnchor]],
    '07 MEP' => [nil, %w[
      M-ACTUATOR IfcActuator M-AIR-TERMINAL IfcAirTerminal M-AIR-TERMINAL-BOX IfcAirTerminalBox M-AIR-TO-AIR-HEAT-RECOVERY IfcAirToAirHeatRecovery
      M-BOILER IfcBoiler M-BURNER IfcBurner M-CHILLER IfcChiller M-COIL IfcCoil M-COMPRESSOR IfcCompressor M-CONDENSER IfcCondenser
      M-COOLED-BEAM IfcCooledBeam M-COOLING-TOWER IfcCoolingTower M-DAMPER IfcDamper M-DUCT-FITTING IfcDuctFitting M-DUCT-SILENCER IfcDuctSilencer
      M-ENGINE IfcEngine M-EVAPORATIVE-COOLER IfcEvaporativeCooler M-EVAPORATOR IfcEvaporator M-FILTER IfcFilter M-HEAT-EXCHANGER IfcHeatExchanger
      M-HUMIDIFIER IfcHumidifier M-MOTOR-CONNECTION IfcMotorConnection M-TUBE-BUNDLE IfcTubeBundle M-VIBRATION-ISOLATOR IfcVibrationIsolator
      E-CABLE-CARRIER-FITTING IfcCableCarrierFitting E-CABLE-CARRIER-SEGMENT IfcCableCarrierSegment E-CABLE-FITTING IfcCableFitting
      E-ELECTRIC-DISTRIBUTION-BOARD IfcElectricDistributionBoard E-ELECTRIC-FLOW-STORAGE IfcElectricFlowStorageDevice
      E-ELECTRIC-GENERATOR IfcElectricGenerator E-ELECTRIC-MOTOR IfcElectricMotor E-ELECTRIC-TIME-CONTROL IfcElectricTimeControl
      E-JUNCTION-BOX IfcJunctionBox E-PROTECTIVE-DEVICE IfcProtectiveDevice E-TRIPPING-UNIT IfcProtectiveDeviceTrippingUnit
      E-TRANSFORMER IfcTransformer P-DISTRIBUTION-CHAMBER IfcDistributionChamberElement P-FLOW-INSTRUMENT IfcFlowInstrument P-FLOW-METER IfcFlowMeter
      P-INTERCEPTOR IfcInterceptor P-PIPE-FITTING IfcPipeFitting P-PUMP IfcPump P-VALVE IfcValve Q-ACCESSORY IfcDiscreteAccessory Q-ALARM IfcAlarm
      Q-AUDIO-VISUAL-APPLIANCE IfcAudioVisualAppliance Q-COMMUNICATIONS-APPLIANCE IfcCommunicationsAppliance Q-CONTROLLER IfcController Q-FAN IfcFan
      Q-FASTENER IfcFastener Q-LAMP IfcLamp Q-MECHANICAL-FASTENER IfcMechanicalFastener Q-MEDICAL-DEVICE IfcMedicalDevice Q-SENSOR IfcSensor
      Q-SOLAR-DEVICE IfcSolarDevice Q-SPACE-HEATER IfcSpaceHeater Q-STACK IfcStackTerminal Q-SWITCH IfcSwitchingDevice Q-TANK IfcTank
      Q-UNITARY-CONTROL-ELEMENT IfcUnitaryControlElement
    ]]
  }.freeze
  COMPACT_SETS = ['00 Annotation', '03 Storeys', '04 Architecture', '05 Interior', '06 Structure', '08 Materials'].freeze

  # The folders, in the order SketchUp sorts them, and the tags of each by their dot name.
  TAG_TREE = [
    ['! INFORMATION', /\A!/], ['# BASIC', /\A(?:#|edge_|face_)/], ['(1) SITE', /\A1\. /], ['(2) BUILDINGS', /\A2\. /], ['(3) BUILDING STORIES', /\A3\. /],
    ['(A) ARCHITECTURAL', /\A[AI]\. /], ['(C) CIVIL', /\AC\. /], ['(E) ELECTRICAL', /\AE\. /], ['(F) FIRE PROTECTION', /\AF\. /], ['(L) LANDSCAPE', /\AL\. /],
    ['(M) MECHANICAL', /\AM\. /], ['(P) PLUMBING', /\AP\. /], ['(Q) EQUIPMENT', /\AQ\. /], ['(S) STRUCTURAL', /\AS\. /],
    ['@ MATERIALS', /\Am_/], ['@ REFERENCES', /\AReference: /], ['@ STATUS', /\A@/]
  ].freeze
  # Folders of the presets up to 1.32.0. Once the preset has moved their tags, the empty ones go.
  OLD_TAG_FOLDERS = IFC_TAG_SETS.map { |f| f['name'] }.freeze

  def self.tag_tree(sets)
    tags = sets.flat_map { |f| f['tags'] }
    TAG_TREE.filter_map do |name, sign|
      own = tags.select { |t| TagNames.dotted(t['name']).match?(sign) }
      { 'name' => name, 'tags' => own } if own.any?
    end
  end

  IFC_BIM_FOLDERS = tag_tree(IFC_TAG_SETS.map do |set|
    rgb, words = IFC_MORE_CLASSES[set['name']]
    by_letter = { 'M' => [70, 150, 110], 'E' => [225, 140, 40], 'P' => [75, 110, 180], 'Q' => [130, 140, 150] }
    more = (words || []).each_slice(2).map { |name, ifc| { 'name' => name, 'rgb' => rgb || by_letter[name[0]] }.merge(ifc == '-' ? {} : { 'ifc' => ifc }) }
    set.merge('tags' => set['tags'] + more)
  end).freeze

  TAG_PRESETS = {
    'ifc_bim' => IFC_BIM_FOLDERS,
    'ifc_compact' => tag_tree(IFC_TAG_SETS.select { |f| COMPACT_SETS.include?(f['name']) }).freeze
  }.freeze

  # Older preset identifiers are still accepted so existing prompts keep working; they map to the neutral presets.
  LEGACY_PRESET_ALIASES = {
    'ifc_full' => 'ifc_bim', # a set of its own in 1.32.0
    'kts_bim_ifc' => 'ifc_bim',
    'vbo_storey' => 'ifc_bim',
    'aia_arch' => 'ifc_compact'
  }.freeze

  def self.parse_tag_color(raw)
    return nil if raw.nil?

    if raw.is_a?(Array) && raw.length >= 3
      rgb = raw[0, 3].map { |v| [[v.to_i, 0].max, 255].min }
      return Sketchup::Color.new(rgb[0], rgb[1], rgb[2])
    end

    text = raw.to_s.strip
    return nil if text.empty? || text == '<>'

    if text =~ /Color\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)/i
      return Sketchup::Color.new(
        [[Regexp.last_match(1).to_i, 0].max, 255].min,
        [[Regexp.last_match(2).to_i, 0].max, 255].min,
        [[Regexp.last_match(3).to_i, 0].max, 255].min
      )
    end

    if text =~ /\A#?([0-9a-f]{6})\z/i
      hex = Regexp.last_match(1)
      return Sketchup::Color.new(hex[0, 2].to_i(16), hex[2, 2].to_i(16), hex[4, 2].to_i(16))
    end

    if text =~ /\A(\d+)\s*,\s*(\d+)\s*,\s*(\d+)\z/
      return Sketchup::Color.new(
        [[Regexp.last_match(1).to_i, 0].max, 255].min,
        [[Regexp.last_match(2).to_i, 0].max, 255].min,
        [[Regexp.last_match(3).to_i, 0].max, 255].min
      )
    end

    nil
  end

  def self.find_line_style(model, dash_name)
    return nil unless model.respond_to?(:line_styles)

    name = dash_name.to_s.strip
    return nil if name.empty? || name.casecmp('default').zero? || name == '<>'

    styles = model.line_styles
    direct = styles[name]
    return direct if direct

    lower = name.downcase
    styles.each do |st|
      return st if st.name.to_s.downcase == lower
    end
    styles.each do |st|
      return st if st.name.to_s.downcase.include?(lower) || lower.include?(st.name.to_s.downcase)
    end
    nil
  end

  def self.find_or_create_tag_folder(layers, folder_name, preset = false)
    return [nil, false] unless layers.respond_to?(:add_folder) && layers.respond_to?(:folders)

    clean = folder_name.to_s.strip
    return [nil, false] if clean.empty?

    # (S) STRUCTURAL takes up the folder a template calls (S) STRUCTURE.
    code = preset && clean[/\A\(\w\)/]
    existing = layers.folders.find { |f| f.name == clean } || (code && layers.folders.find { |f| f.name.start_with?(code) })
    return [existing, false] if existing

    [layers.add_folder(clean), true]
  end

  NAME_HEADERS = ['name', 'tag', 'tag name', 'layer', 'aia layer', 'tag trong sketchup'].freeze
  FOLDER_HEADERS = ['tag folder', 'folder', "th\u01B0 m\u1EE5c", 'thu muc'].freeze
  COLOR_HEADERS = ['color', 'colour', 'rgb', "m\u00E0u", 'mau'].freeze
  DASH_HEADERS = ['dash', 'dashes', 'line_style', 'line style'].freeze
  IFC_HEADERS = ['ifc', 'ifc_class', 'ifc class', 'ifc entity'].freeze
  SKIPPED_TAG_NAMES = ['untagged', 'unttagged', 'layer0'].freeze

  # Finds a header row in the first rows of a sheet. A column whose header names a tag wins over a
  # plain "Name" column, so sheets with both (English name + tag) use the tag column.
  def self.detect_tag_header(rows)
    rows.first(20).each_with_index do |row, index|
      heads = row.map { |c| c.to_s.strip.downcase }
      name_col = heads.index { |h| NAME_HEADERS.include?(h) && h != 'name' && h != 'layer' } ||
                 heads.index { |h| h.end_with?(' tags') } ||
                 heads.index { |h| NAME_HEADERS.include?(h) }
      next unless name_col

      return {
        'row' => index,
        'name' => name_col,
        'folder' => heads.index { |h| FOLDER_HEADERS.include?(h) },
        'color' => heads.index { |h| COLOR_HEADERS.include?(h) },
        'dash' => heads.index { |h| DASH_HEADERS.include?(h) },
        'ifc' => heads.index { |h| IFC_HEADERS.include?(h) }
      }
    end
    nil
  end

  def self.parse_tag_rows_to_folders(rows)
    header = detect_tag_header(rows)
    return parse_legacy_tag_rows(rows) unless header

    folders = []
    by_name = {}
    seen = {}
    current_folder = ''
    rows.drop(header['row'] + 1).each do |row|
      cells = row.map { |c| c.to_s.strip }
      name = cells[header['name']].to_s
      next if name.empty?

      # "<> Folder" rows (original layout) start a folder when the sheet has no folder column.
      if !header['folder'] && (name.start_with?('<') || cells[header['name'] + 1] == '<>')
        current_folder = name.sub(/\A<>\s*/, '').strip
        current_folder = name if current_folder.empty?
        next
      end
      next if SKIPPED_TAG_NAMES.include?(name.downcase) || seen[name.downcase]

      seen[name.downcase] = true
      fname = header['folder'] ? cells[header['folder']].to_s : current_folder
      folder = by_name[fname] ||= begin
        f = { 'name' => fname, 'tags' => [] }
        folders << f
        f
      end
      entry = { 'name' => name }
      %w[color dash ifc].each do |key|
        col = header[key]
        entry[key] = cells[col] if col && cells[col] && !cells[col].empty?
      end
      folder['tags'] << entry
    end
    folders.reject { |f| f['tags'].empty? }
  end

  # Original layout: tag name in column 0, colour in 1, dash in 2, folders as "<> Folder" rows.
  def self.parse_legacy_tag_rows(rows)
    folders = []
    current = nil

    rows.each do |row|
      cells = row.map { |c| c.to_s.strip }
      next if cells.empty? || cells[0].empty?

      first = cells[0]
      if first.start_with?('<') || (cells[1] && cells[1] == '<>')
        fname = first.sub(/\A<>\s*/, '').strip
        fname = first if fname.empty?
        current = { 'name' => fname, 'tags' => [] }
        folders << current
        next
      end
      next if SKIPPED_TAG_NAMES.include?(first.downcase)

      unless current
        current = { 'name' => '', 'tags' => [] }
        folders << current
      end

      tag_entry = { 'name' => first }
      tag_entry['color'] = cells[1] if cells[1] && !cells[1].empty?
      tag_entry['dash'] = cells[2] if cells[2] && !cells[2].empty?
      current['tags'] << tag_entry
    end

    folders.reject { |f| f['tags'].empty? }
  end

  # Minimal pure-Ruby ZIP reader (Central Directory) to read .xlsx XML entries with zero external gems.
  def self.read_zip_entries(zip_path)
    data = File.binread(zip_path)
    eocd = data.rindex("PK\x05\x06".b)
    raise ArgumentError, 'Invalid .xlsx archive (missing ZIP directory).' unless eocd

    cd_size, cd_offset = data[eocd + 12, 8].unpack('VV')
    entries = {}
    pos = cd_offset
    limit = cd_offset + cd_size

    while pos < limit && data[pos, 4] == "PK\x01\x02".b
      method, comp_size, _uncomp_size, name_len, extra_len, comment_len =
        data[pos + 10, 24].unpack('v x8 V V v v v')
      local_offset = data[pos + 42, 4].unpack1('V')
      name = data[pos + 46, name_len].force_encoding('UTF-8')
      pos += 46 + name_len + extra_len + comment_len

      next unless name == 'xl/sharedStrings.xml' || name.match?(%r{\Axl/worksheets/sheet\d+\.xml\z})

      lh_name_len, lh_extra_len = data[local_offset + 26, 4].unpack('vv')
      payload_start = local_offset + 30 + lh_name_len + lh_extra_len
      raw = data[payload_start, comp_size]
      entries[name] = if method == 0
                        raw
                      elsif method == 8
                        Zlib::Inflate.new(-Zlib::MAX_WBITS).inflate(raw)
                      else
                        next
                      end
    end
    entries
  end

  def self.parse_xlsx_tag_file(path)
    entries = read_zip_entries(path)
    sheets = entries.keys.grep(%r{\Axl/worksheets/sheet\d+\.xml\z}).sort_by { |n| n[/\d+/].to_i }
    raise ArgumentError, 'No worksheet found in .xlsx file.' if sheets.empty?

    shared = []
    if entries['xl/sharedStrings.xml']
      ss_doc = REXML::Document.new(entries['xl/sharedStrings.xml'])
      ss_doc.elements.each("//*[local-name()='si']") do |si|
        buf = +''
        si.elements.each(".//*[local-name()='t']") { |t| buf << t.text.to_s }
        shared << buf
      end
    end

    # Use the first sheet that has a recognised header row (e.g. a "Tags" sheet after an intro sheet);
    # fall back to the first sheet in the original column layout.
    tables = sheets.map { |name| xlsx_sheet_rows(entries[name], shared) }
    table = tables.find { |rows| detect_tag_header(rows) } || tables.first
    parse_tag_rows_to_folders(table)
  end

  def self.xlsx_sheet_rows(sheet_xml, shared)
    rows = []
    # local-name() so sheets written with a namespace prefix (<x:row>) parse the same as plain ones.
    REXML::Document.new(sheet_xml).elements.each("//*[local-name()='sheetData']/*[local-name()='row']") do |row_el|
      vals = []
      row_el.elements.each("*[local-name()='c']") do |c_el|
        col = xlsx_column_index(c_el.attributes['r'])
        vals.fill('', vals.size...col) if col && col > vals.size
        v_el = c_el.elements["*[local-name()='v']"]
        vals << if c_el.attributes['t'] == 'inlineStr'
                  c_el.elements.to_a(".//*[local-name()='t']").map { |t| t.text.to_s }.join
                elsif v_el.nil? || v_el.text.nil?
                  ''
                elsif c_el.attributes['t'] == 's'
                  shared[v_el.text.to_i].to_s
                else
                  v_el.text.to_s
                end
      end
      rows << vals if vals.any? { |x| !x.strip.empty? }
    end
    rows
  end

  # "C12" -> 2 (zero-based column). Keeps columns aligned when empty cells are omitted from the XML.
  def self.xlsx_column_index(ref)
    letters = ref.to_s[/\A[A-Z]+/]
    return nil unless letters

    letters.each_char.reduce(0) { |acc, ch| acc * 26 + (ch.ord - 64) } - 1
  end

  def self.parse_tag_template_file(path)
    ext = File.extname(path).downcase
    case ext
    when '.json'
      parsed = JSON.parse(File.read(path, encoding: 'UTF-8'))
      folders = parsed.is_a?(Hash) ? parsed['folders'] : parsed
      raise ArgumentError, 'JSON file must contain a "folders" array.' unless folders.is_a?(Array)

      folders
    when '.csv'
      rows = CSV.read(path, encoding: 'bom|utf-8')
      parse_tag_rows_to_folders(rows)
    when '.xlsx'
      parse_xlsx_tag_file(path)
    else
      raise ArgumentError, "Unsupported tag template format: #{ext}. Use .xlsx, .csv, or .json."
    end
  end

  def self.drop_old_tag_folders(layers)
    return unless layers.respond_to?(:remove_folder)

    layers.folders.to_a.each { |f| layers.remove_folder(f) if OLD_TAG_FOLDERS.include?(f.name) && f.layers.to_a.empty? && f.folders.to_a.empty? }
  end

  # MCP entry point: same token check and Yes/No confirmation as the geometry tools.
  # The Load Tag Template menu calls setup_tags directly because the user started it.
  def self.setup_tags_via_mcp(model, request)
    raise 'The active model changed. Call model_info again.' unless request['model_token'] == model_token(model)

    preset = request['preset'].to_s.strip.downcase
    preset = LEGACY_PRESET_ALIASES.fetch(preset, preset)
    folders = []
    folders.concat(TAG_PRESETS.fetch(preset, [])) unless preset.empty?
    folders.concat(request['folders']) if request['folders'].is_a?(Array)
    tag_count = folders.sum { |f| f.is_a?(Hash) && f['tags'].is_a?(Array) ? f['tags'].size : 0 }
    names = folders.map { |f| f.is_a?(Hash) ? f['name'].to_s : '' }.reject(&:empty?).first(12)
    model_name = model.title.empty? ? 'Untitled' : model.title
    preview = "#{preset.empty? ? (folders.empty? ? 'No new tags' : 'Custom folders') : "Preset: #{preset}"}\n#{folders.size} folders, #{tag_count} tags\n#{names.join("\n")}"
    preview += "\nWrite the tag names of this model like #{TagNames.naming(request['naming']) == 'dot' ? 'A. DOOR' : 'A-DOOR'}" if request['naming']
    preview += "\nAdd textures to colour-only m_* materials" if request['textures'] == true
    raise 'User declined in SketchUp.' unless confirm_edit("Create or update tags in #{model_name}?\n\n#{preview}")

    setup_tags(request)
  end

  def self.setup_tags(params)
    model = Sketchup.active_model
    raise 'No active SketchUp model.' unless model

    preset = params['preset'].to_s.strip.downcase
    preset = LEGACY_PRESET_ALIASES.fetch(preset, preset)
    custom_folders = params['folders']
    folder_specs = []
    naming = params['naming'] && TagNames.naming(params['naming'])
    # A preset follows the way the file already writes its tags, so that it never gets a second set.
    dot = naming ? naming == 'dot' : TagNames.file_dotted?(model.layers)

    unless preset.empty?
      unless TAG_PRESETS.key?(preset)
        raise ArgumentError, "Unknown preset '#{preset}'. Available: #{TAG_PRESETS.keys.join(', ')}."
      end

      wanted = TAG_PRESETS[preset]
      wanted = wanted.map { |f| f.merge('tags' => f['tags'].map { |t| t.merge('name' => TagNames.dotted(t['name']), 'hyphen' => t['name']) }) } if dot
      wanted = wanted.map { |f| f.merge('preset' => true) }
      folder_specs.concat(wanted)
    end

    if custom_folders.is_a?(Array)
      raise ArgumentError, 'folders supports at most 50 folders per call.' if custom_folders.length > 50

      folder_specs.concat(custom_folders)
    end

    raise ArgumentError, 'Provide preset ("ifc_bim", "ifc_compact"), naming or a non-empty folders array.' if folder_specs.empty? && !naming && params['textures'] != true

    layers = model.layers
    created_folders = 0
    created_tags = 0
    updated_tags = 0
    names = nil

    model.start_operation('Setup Tags', true)
    begin
      names = TagNames.rename(layers, naming) if naming
      folder_specs.each do |fspec|
        next unless fspec.is_a?(Hash)

        fname = fspec['name'].to_s.strip
        tags_list = fspec['tags']
        next unless tags_list.is_a?(Array) && !tags_list.empty?

        folder_obj = nil
        unless fname.empty?
          folder_obj, was_created = find_or_create_tag_folder(layers, fname, fspec['preset'])
          created_folders += 1 if was_created
        end

        tags_list.each do |tspec|
          tname = tspec.is_a?(Hash) ? tspec['name'].to_s.strip : tspec.to_s.strip
          next if tname.empty? || tname.casecmp('untagged').zero? || tname.casecmp('layer0').zero?

          # A file with A-WALL may write one tag as #2d_graphic: that is ANNO-2D, and the preset makes no second one.
          existing = fspec['preset'] ? TagNames.find(layers, tname) : layers[tname]
          if existing
            tag = existing
            updated_tags += 1
          else
            tag = layers.add(tname)
            created_tags += 1
          end

          if tspec.is_a?(Hash)
            col = parse_tag_color(tspec['rgb'] || tspec['color'])
            tag.color = col if col && tag.respond_to?(:color=)

            dash_style = find_line_style(model, tspec['dash'] || tspec['dashes'])
            tag.line_style = dash_style if dash_style && tag.respond_to?(:line_style=)

            tag.set_attribute(TAG_DICTIONARY, TagNames::KEY, tspec['hyphen']) if tspec['hyphen'] && tag.respond_to?(:set_attribute)
            ifc_class = tspec['ifc'].to_s.strip
            if ifc_class.match?(/\AIfc[A-Za-z]{2,60}\z/) && tag.respond_to?(:set_attribute)
              tag.set_attribute(TAG_DICTIONARY, 'ifc_class', ifc_class)
            end
          end

          folder_obj.add_layer(tag) if folder_obj && folder_obj.respond_to?(:add_layer)
        end
      end

      drop_old_tag_folders(layers) unless preset.empty?

      materials = params['materials'] == true ? load_tag_materials(model, folder_specs) : nil
      textures = params['textures'] == true ? add_tag_textures(model) : nil
      model.commit_operation
    rescue StandardError
      model.abort_operation
      raise
    end

    {
      'preset' => preset.empty? ? nil : preset,
      'created_folders' => created_folders,
      'created_tags' => created_tags,
      'updated_tags' => updated_tags,
      'total_model_tags' => layers.size,
      'naming' => names,
      'materials' => materials,
      'textures' => textures,
      'naming_note' => (dot ? 'This file writes A. WALL. The building tools take A-WALL or A. WALL and find the same tag.' : nil),
      'next_step' => (created_tags.positive? ? 'Tell the user: while tags are still empty, SketchUp may ask on saving whether to purge unused items. Answer No, or the empty tags are removed.' : nil)
    }.compact
  end

  # Real size of one texture tile, by material family, when a picture is loaded for an m_* tag.
  MATERIAL_TILE_MM = {
    'brick' => 800, 'block' => 1200, 'concrete' => 2000, 'stone' => 1200, 'ceramic' => 600, 'flooring' => 1200,
    'wood' => 1000, 'board' => 1200, 'roofing' => 1000, 'cladding' => 1200, 'earth' => 2000, 'sand' => 2000
  }.freeze

  def self.material_file(tag_name, extensions)
    stems = [tag_name, tag_name.tr('#', '_')].uniq
    stems.product(extensions).map { |stem, ext| File.join(MATERIALS_DIR, "#{stem}#{ext}") }.find { |f| File.file?(f) }
  end

  # SketchUp's own textured materials, used when the materials folder has nothing for a tag.
  # First match wins, so specific words come before general ones. Glass keeps its plain see-through colour.
  BUILTIN_TEXTURES = [
    [/perforat|duc_lo/, 'Metal/Metal_Perforated_03_1K.skm'],
    [/cladding/, 'Metal/Metal_Cladding_01_1K.skm'],
    [/metal|steel|alumin|rhs|iron/, 'Metal/Metal_06_1K.skm'],
    [/brick/, 'Brick/Brick_01_1K.skm'],
    [/marble|stone|granite/, 'Stone/Marble_01_1K.skm'],
    [/concrete|screed|block/, 'Asphalt & Concrete/Concrete_02_1K.skm'],
    [/asphalt|road/, 'Asphalt & Concrete/Asphalt_01_1K.skm'],
    [/ceramic|tile/, 'Tile/Tile_Exterior_07_1K.skm'],
    [/flooring|parquet/, 'Wood/Wood_Floor_01_1K.skm'],
    [/board|plywood/, 'Wood/Plywood_01_1K.skm'],
    [/wood|timber/, 'Wood/Wood_Planks_01_1K.skm'],
    [/plaster|render|paint/, 'Plaster/Plaster_02_1K.skm'],
    [/roof/, 'Roofing/Roofing_01_1K.skm'],
    [/gravel|sand/, 'Ground/Gravel_01_1K.skm'],
    [/earth|soil/, 'Ground/Soil_03_1K.skm'],
    [/grass|lawn/, 'Ground/Forest_Floor_01_1K.skm']
  ].freeze

  def self.builtin_materials_dirs
    year = "SketchUp 20#{Sketchup.version.to_i}"
    [Sketchup.find_support_file('Materials'),
     ENV['ProgramData'] && File.join(ENV['ProgramData'], 'SketchUp', year, 'SketchUp', 'Materials'),
     ENV['APPDATA'] && File.join(ENV['APPDATA'], 'SketchUp', year, 'SketchUp', 'Materials')].compact.uniq.select { |d| File.directory?(d) }
  rescue StandardError
    []
  end

  def self.builtin_texture_file(tag_name)
    return nil if tag_name.include?('glass')

    rule = BUILTIN_TEXTURES.find { |re, _| tag_name.downcase.match?(re) }
    return nil unless rule

    builtin_materials_dirs.map { |d| File.join(d, rule[1]) }.find { |f| File.file?(f) }
  end

  # Gives a colour-only material the texture of a .skm (its own texture, colour and tile size), then
  # removes the copy SketchUp loaded. Returns true when a texture was added.
  def self.texture_from_skm(model, mat, skm)
    loaded = model.materials.load(skm)
    return false unless loaded&.texture

    tmp = File.join(Dir.tmpdir, "aisb_tex_#{Process.pid}_#{rand(1_000_000)}.png")
    begin
      loaded.texture.write(tmp)
      w = loaded.texture.width
      h = loaded.texture.height
      mat.texture = tmp
      mat.texture.size = [w, h] if mat.texture
    ensure
      File.delete(tmp) if File.exist?(tmp)
    end
    model.materials.remove(loaded) if loaded.valid? && loaded != mat
    !mat.texture.nil?
  end

  # Adds a texture to every m_* material that has only a colour: the user's <tag>.skm or picture in the
  # materials folder first, else SketchUp's own material for that family. Materials that already have a
  # texture are never touched.
  def self.add_tag_textures(model)
    report = { 'textured' => [], 'already_textured' => [], 'no_match' => [] }
    model.materials.to_a.select { |m| m.name.start_with?('m_') }.each do |mat|
      if mat.texture
        report['already_textured'] << mat.name
        next
      end
      picture = material_file(mat.name, %w[.jpg .jpeg .png])
      skm = material_file(mat.name, ['.skm']) || (picture ? nil : builtin_texture_file(mat.name))
      done = false
      if picture
        mat.texture = picture
        family = MATERIAL_TILE_MM.keys.find { |k| mat.name.include?(k) }
        tile = (MATERIAL_TILE_MM[family] || 1000).mm
        mat.texture.size = [tile, tile] if mat.texture
        done = !mat.texture.nil?
      elsif skm && model.materials.respond_to?(:load)
        done = texture_from_skm(model, mat, skm)
      end
      (done ? report['textured'] : report['no_match']) << mat.name
    end
    report
  end

  # One material per m_* tag, named like the tag, so cut faces and the KEY board find it.
  # A material that already exists (from the office template) is never changed. A <tag>.skm file in the
  # materials folder is loaded first; else a <tag>.jpg/.png picture; else a plain colour from the tag.
  def self.load_tag_materials(model, folder_specs)
    names = folder_specs.flat_map { |f| f.is_a?(Hash) && f['tags'].is_a?(Array) ? f['tags'] : [] }
                        .map { |t| t.is_a?(Hash) ? t['name'].to_s.strip : t.to_s.strip }
    names.concat(model.layers.map(&:name))
    names = names.select { |n| n.start_with?('m_') }.uniq
    report = { 'kept' => [], 'loaded_skm' => [], 'textured' => [], 'colour_only' => [] }
    names.each do |name|
      if model.materials[name]
        report['kept'] << name
        next
      end
      skm = material_file(name, ['.skm'])
      if skm && model.materials.respond_to?(:load)
        mat = model.materials.load(skm)
        mat.name = name if mat && mat.name != name && model.materials[name].nil?
        if mat
          report['loaded_skm'] << name
          next
        end
      end
      mat = model.materials.add(name)
      layer = model.layers[name]
      mat.color = layer ? layer.color : Sketchup::Color.new(180, 180, 180)
      picture = material_file(name, %w[.jpg .jpeg .png])
      if picture
        mat.texture = picture
        family = MATERIAL_TILE_MM.keys.find { |k| name.include?(k) }
        tile = (MATERIAL_TILE_MM[family] || 1000).mm
        mat.texture.size = [tile, tile] if mat.texture
        report['textured'] << name
      else
        report['colour_only'] << name
      end
    end
    report['materials_dir'] = MATERIALS_DIR
    report
  end

  def self.material_summary(report)
    return '' unless report

    "\nm_* materials kept: #{report['kept'].size}, from .skm: #{report['loaded_skm'].size}, " \
      "from pictures: #{report['textured'].size}, colour only: #{report['colour_only'].size}"
  end

  def self.load_tag_template_dialog
    choices = [
      'IFC4 BIM (Full)',
      'IFC4 BIM (Compact)',
      'Import Company Template (.xlsx / .csv / .json)...'
    ]
    writing = ['A-DOOR', 'A. DOOR']
    now = writing[TagNames.file_dotted?(Sketchup.active_model.layers) ? 1 : 0]
    res = UI.inputbox(['Tag Template:', 'Tag names (a change renames the tags in this file):', 'Create missing m_* materials:', 'Add textures to colour-only m_* materials:'],
                      [choices[0], now, 'Yes', 'Yes'], [choices.join('|'), writing.join('|'), 'Yes|No', 'Yes|No'],
                      'AI Sketch Bridge — Load Tag Template')
    return unless res

    selected = res[0].to_s
    with_materials = res[2] == 'Yes'
    with_textures = res[3] == 'Yes'
    presets = { choices[0] => 'ifc_bim', choices[1] => 'ifc_compact' }
    summary = if presets[selected]
                setup_tags({ 'preset' => presets[selected], 'naming' => (res[1] == now ? nil : { writing[0] => 'hyphen', writing[1] => 'dot' }[res[1]]), 'materials' => with_materials, 'textures' => with_textures })
              else
                path = UI.openpanel('Select Tag Template (.xlsx / .csv / .json)', '', 'Tag Templates|*.xlsx;*.csv;*.json||')
                return if path.nil? || path.empty? || !File.file?(path)

                folders = parse_tag_template_file(path)
                setup_tags({ 'folders' => folders, 'materials' => with_materials, 'textures' => with_textures })
              end

    UI.messagebox(
      "Loaded Tag Template!\n\n" \
      "Folders created: #{summary['created_folders']}\n" \
      "Tags created: #{summary['created_tags']}\n" \
      "Tags updated: #{summary['updated_tags']}\n" \
      "Total tags in model: #{summary['total_model_tags']}" \
      "#{material_summary(summary['materials'])}" \
      "#{summary['textures'] ? "\nTextures added: #{summary['textures']['textured'].size}, already textured: #{summary['textures']['already_textured'].size}, no match: #{summary['textures']['no_match'].size}" : ''}"
    )
  rescue StandardError => e
    UI.messagebox("Load Tag Template failed: #{e.message}")
  end
end
