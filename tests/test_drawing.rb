# frozen_string_literal: true

# Tests for the read_drawing DXF reader. Runs with plain Ruby (no SketchUp).
# The drawings are synthetic and written by this test.
require 'json'
require 'tmpdir'
require_relative '../ai_sketch_bridge/drawing'

D = AISketchBridge::Drawing
$failures = 0

def check(label, cond)
  if cond
    puts "ok   #{label}"
  else
    $failures += 1
    puts "FAIL #{label}"
  end
end

def raises(label)
  yield
  check(label, false)
rescue ArgumentError => e
  check("#{label} (#{e.message[0, 60]})", true)
end

def dxf(pairs)
  pairs.each_slice(2).map { |c, v| "#{c.to_s.rjust(3)}\n#{v}\n" }.join
end

def header(version: 'AC1021', units: 4, codepage: 'ANSI_1252')
  [0, 'SECTION', 2, 'HEADER', 9, '$ACADVER', 1, version, 9, '$DWGCODEPAGE', 3, codepage,
   9, '$INSUNITS', 70, units, 9, '$EXTMIN', 10, 0, 20, 0, 30, 0, 9, '$EXTMAX', 10, 1000, 20, 800, 30, 0, 0, 'ENDSEC']
end

def tables
  [0, 'SECTION', 2, 'TABLES', 0, 'TABLE', 2, 'LAYER', 70, 2,
   0, 'LAYER', 2, 'WALL', 70, 0, 62, 7, 0, 'LAYER', 2, 'GRID', 70, 1, 62, -3,
   0, 'ENDTAB', 0, 'ENDSEC']
end

def blocks
  [0, 'SECTION', 2, 'BLOCKS',
   # Grid block: two axis lines and a dimension, base point (10, 10).
   0, 'BLOCK', 8, '0', 2, 'GRIDBLK', 70, 0, 10, 10, 20, 10, 30, 0,
   0, 'LINE', 8, 'GRID', 10, 10, 20, 10, 30, 0, 11, 10, 21, 510, 31, 0,
   0, 'LINE', 8, 'GRID', 10, 310, 20, 10, 30, 0, 11, 310, 21, 510, 31, 0,
   0, 'DIMENSION', 8, 'DIM', 2, '*D1', 10, 310, 20, 600, 30, 0, 13, 10, 23, 550, 33, 0, 14, 310, 24, 550, 34, 0, 70, 32, 42, 300.0,
   0, 'ENDBLK', 8, '0',
   # Door block: 90 x 10 rectangle in layer 0 (takes the insert's layer).
   0, 'BLOCK', 8, '0', 2, 'DOOR90', 70, 2, 10, 0, 20, 0, 30, 0,
   0, 'LWPOLYLINE', 8, '0', 90, 4, 70, 1, 10, 0, 20, 0, 10, 90, 20, 0, 10, 90, 20, 10, 10, 0, 20, 10,
   0, 'ATTDEF', 8, '0', 1, '', 2, 'MARK', 10, 0, 20, 0,
   0, 'ENDBLK', 8, '0',
   0, 'ENDSEC']
end

def entities(extra = [])
  [0, 'SECTION', 2, 'ENTITIES',
   0, 'LWPOLYLINE', 8, 'WALL', 90, 4, 70, 1, 10, 0, 20, 0, 10, 400, 20, 0, 10, 400, 20, 20, 10, 0, 20, 20,
   0, 'LWPOLYLINE', 8, 'WALL', 90, 3, 70, 0, 10, 0, 20, 100, 42, 1.0, 10, 50, 20, 100, 10, 100, 20, 100,
   0, 'MTEXT', 8, 'TEXT', 10, 100, 20, 700, 40, 25, 1, '{\\fArial|b1;M\\U+1EB6T B\\U+1EB0NG}\\PT\\U+1EA6NG 1',
   0, 'TEXT', 8, 'TEXT', 10, 900, 20, 50, 40, 5, 1, 'D%%c12',
   0, 'DIMENSION', 8, 'DIM', 2, '*D2', 10, 400, 20, -50, 30, 0, 13, 0, 23, 0, 33, 0, 14, 400, 24, 0, 34, 0, 70, 32, 42, 400.0,
   0, 'INSERT', 8, 'GRID', 2, 'GRIDBLK', 10, 1000, 20, 1000, 30, 0,
   0, 'INSERT', 8, 'DOORS', 66, 1, 2, 'DOOR90', 10, 200, 20, 0, 30, 0, 50, 90,
   0, 'ATTRIB', 8, 'DOORS', 10, 200, 20, 0, 1, 'D1', 2, 'MARK',
   0, 'SEQEND', 8, 'DOORS',
   0, 'CIRCLE', 8, 'COL', 10, 300, 20, 300, 30, 0, 40, 15,
   0, 'CIRCLE', 8, 'MIRROR', 10, 300, 20, 300, 30, 0, 40, 15, 210, 0, 220, 0, 230, -1,
   0, 'POLYLINE', 8, 'OLD', 66, 1, 70, 1,
   0, 'VERTEX', 8, 'OLD', 10, 0, 20, 500,
   0, 'VERTEX', 8, 'OLD', 10, 100, 20, 500,
   0, 'VERTEX', 8, 'OLD', 10, 100, 20, 600,
   0, 'SEQEND', 8, 'OLD'] + extra + [0, 'ENDSEC']
end

def write(dir, name, body, binary: false)
  path = File.join(dir, name)
  File.binwrite(path, binary ? body : body.b)
  D.clear_cache
  path
end

Dir.mktmpdir do |dir|
  path = write(dir, 'plan.dxf', dxf(header + tables + blocks + entities + [0, 'EOF']))

  s = D.read('path' => path)
  check('summary units mm', s['units'] == 'mm' && s['mm_per_unit'] == 1.0)
  check('summary extents from header', s['extents_mm'] == [0.0, 0.0, 1000.0, 800.0])
  check('summary counts layers', s['layers'].find { |l| l['name'] == 'WALL' }['entities'] == { 'polyline' => 2 })
  check('summary marks off/frozen layers', s['layers'].find { |l| l['name'] == 'GRID' }.values_at('off', 'frozen') == [true, true])
  door = s['blocks'].find { |b| b['name'] == 'DOOR90' }
  check('summary block size', door && door['size_mm'] == [90.0, 10.0])
  check('MTEXT formatting and \\U+ escapes decoded', s['texts'].any? { |t| t['text'] == "MẶT BẰNG\nTẦNG 1" })
  check('TEXT %%c becomes Ø', s['texts'].any? { |t| t['text'] == 'DØ12' })
  check('block attributes listed', s['texts'].any? { |t| t['attributes'] == { 'MARK' => 'D1' } })
  check('dimension count', s['dimension_count'] == 1)

  e = D.read('path' => path, 'mode' => 'extract')
  ents = e['entities']
  check('extract returns all top-level entities', e['matched'] == ents.size && ents.size == 10)
  wall = ents.find { |x| x['t'] == 'P' && x['closed'] && x['layer'] == 'WALL' }
  check('closed polyline points', wall['pts'] == [[0.0, 0.0], [400.0, 0.0], [400.0, 20.0], [0.0, 20.0]])
  arc = ents.find { |x| x['t'] == 'P' && x['bulges'] }
  check('polyline bulges kept', arc['bulges'] == [1.0, 0.0, 0.0])
  dim = ents.find { |x| x['t'] == 'D' }
  check('dimension value and points', dim['value_mm'] == 400.0 && dim['p1'] == [0.0, 0.0] && dim['p2'] == [400.0, 0.0])
  ins = ents.find { |x| x['t'] == 'I' && x['name'] == 'DOOR90' }
  check('rotated insert bbox', ins['bbox_mm'] == [190.0, 0.0, 200.0, 90.0] && ins['rot'] == 90.0)
  check('insert attributes', ins['attributes'] == { 'MARK' => 'D1' })
  mirror = ents.find { |x| x['layer'] == 'MIRROR' }
  check('OCS extrusion (0,0,-1) mirrors X', mirror['c'] == [-300.0, 300.0])
  old = ents.find { |x| x['layer'] == 'OLD' }
  check('old-style POLYLINE with VERTEX', old['closed'] && old['pts'].size == 3)

  g = D.read('path' => path, 'mode' => 'extract', 'expand_blocks' => ['GRIDBLK'], 'layers' => %w[GRID DIM],
             'origin_mm' => [1000, 1000], 'types' => %w[line dimension])
  lines = g['entities'].select { |x| x['t'] == 'L' }
  check('expanded grid lines are in world mm relative to origin', lines.map { |x| x['p'] } == [[0.0, 0.0, 0.0, 500.0], [300.0, 0.0, 300.0, 500.0]])
  check('expanded entities name their block', lines.all? { |x| x['from_block'] == 'GRIDBLK' })
  gdim = g['entities'].find { |x| x['t'] == 'D' && x['from_block'] }
  check('dimension inside expanded block', gdim && gdim['value_mm'] == 300.0 && gdim['p2'] == [300.0, 540.0])

  r = D.read('path' => path, 'mode' => 'extract', 'region' => { 'min_mm' => [250, 250], 'max_mm' => [350, 350] })
  check('region keeps only intersecting entities', r['entities'].map { |x| x['layer'] } == ['COL'])
  lim = D.read('path' => path, 'mode' => 'extract', 'limit' => 2)
  check('limit truncates', lim['returned'] == 2 && lim['truncated'] && lim['matched'] == 10)
  door_layer = D.read('path' => path, 'mode' => 'extract', 'expand_blocks' => ['DOOR90'], 'layers' => ['DOORS'])
  check('layer 0 inside a block takes the insert layer', door_layer['entities'].size == 1 && door_layer['entities'][0]['pts'][1] == [200.0, 90.0])

  cm = write(dir, 'cm.dxf', dxf(header(units: 5) + entities + [0, 'EOF']))
  c = D.read('path' => cm, 'mode' => 'extract', 'types' => ['dimension'])
  check('cm drawing scaled to mm', c['units'] == 'cm' && c['entities'][0]['value_mm'] == 4000.0 && c['entities'][0]['p2'] == [4000.0, 0.0])

  old_body = dxf(header(version: 'AC1015', codepage: 'ANSI_1258') + [0, 'SECTION', 2, 'ENTITIES', 0, 'TEXT', 8, 'T', 10, 0, 20, 0, 40, 5, 1, "T\xC3NG".b, 0, 'ENDSEC', 0, 'EOF'])
  vn = write(dir, 'vn.dxf', old_body.b, binary: true)
  check('Windows-1258 text in an R2000 file', D.read('path' => vn)['texts'][0]['text'] == 'TĂNG')
  # 1258 writes "Ầ" as A-circumflex (0xC2) + combining grave (0xCC); the reader returns NFC.
  nfd_body = dxf(header(version: 'AC1015', codepage: 'ANSI_1258') + [0, 'SECTION', 2, 'ENTITIES', 0, 'TEXT', 8, 'T', 10, 0, 20, 0, 40, 5, 1, "T\xC2\xCCNG".b, 0, 'ENDSEC', 0, 'EOF'])
  nfd = write(dir, 'nfd.dxf', nfd_body.b, binary: true)
  check('combining marks are composed (NFC)', D.read('path' => nfd)['texts'][0]['text'] == 'TẦNG')

  raises('rejects .pdf') { D.read('path' => File.join(dir, 'plan.pdf')) }
  raises('rejects missing file') { D.read('path' => File.join(dir, 'none.dxf')) }
  raises('rejects empty path') { D.read('path' => ' ') }
  raises('rejects bad mode') { D.read('path' => path, 'mode' => 'write') }
  raises('rejects bad region') { D.read('path' => path, 'mode' => 'extract', 'region' => { 'min_mm' => [5, 5], 'max_mm' => [1, 1] }) }
  raises('rejects bad types') { D.read('path' => path, 'mode' => 'extract', 'types' => ['solid3d']) }
  raises('rejects limit over 2000') { D.read('path' => path, 'mode' => 'extract', 'limit' => 5000) }
  bin = write(dir, 'bin.dxf', "AutoCAD Binary DXF\r\n\x1A\x00".b, binary: true)
  raises('rejects binary DXF') { D.read('path' => bin) }
  junk = write(dir, 'junk.dxf', "hello\nworld\n")
  raises('rejects non-DXF text') { D.read('path' => junk) }

  hatch = [0, 'HATCH', 8, 'FILL', 10, 0, 20, 0, 30, 0, 2, 'SOLID', 70, 1, 91, 1, 92, 2, 72, 0, 73, 1, 93, 4,
           10, 10, 20, 10, 10, 60, 20, 10, 10, 60, 20, 40, 10, 10, 20, 40, 97, 0, 75, 0, 76, 1, 98, 1, 10, -90000, 20, -9000]
  hp = write(dir, 'hatch.dxf', dxf(header + entities(hatch) + [0, 'EOF']))
  h = D.read('path' => hp, 'mode' => 'extract', 'types' => ['hatch'])['entities'][0]
  check('hatch bbox ignores elevation and seed points', h['bbox_mm'] == [10.0, 10.0, 60.0, 40.0])

  json = JSON.generate(D.read('path' => path, 'mode' => 'extract'))
  check('result is JSON', json.start_with?('{'))
end

turns = [[11, 0, 21, 1], [50, 30], [11, 1, 21, 0], []].map { |more| D.build_entity('MTEXT', [8, '0', 10, 0, 20, 0, 40, 5, 1, '6400', *more].each_slice(2).map { |c, v| [c, v.to_s] })[:rot].round(3) }
check("the turn of MTEXT comes from its direction or its angle: #{turns}", turns == [90.0, 30.0, 0.0, 0.0])

if $failures.zero?
  puts 'drawing: OK'
else
  puts "drawing: #{$failures} failed"
  exit 1
end
