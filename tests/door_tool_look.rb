# The door tool in real SketchUp, with pictures of the screen: hover, arrow keys, typed distance, doors in a wall that
# turns a corner. Clears the open model: run it in an empty test window with the plugin of this checkout loaded.
# $env:LOOK_OUT = 'an empty folder'; SketchUp.exe -RubyStartup tests\door_tool_look.rb
require 'json'; require 'fileutils'
module LookDoors
  B = AISketchBridge; OUT = ENV['LOOK_OUT']; R = []
  def self.note(k, v) = (R << [k, v]; File.write(File.join(OUT, 'look.json'), JSON.pretty_generate(R)))
  def self.step(name)
    note(name, yield)
  rescue Exception => e
    note(name, "ERROR #{e.class}: #{e.message} @ #{e.backtrace.first(4).join(' | ')}")
  end
  def self.shot(name)
    Sketchup.active_model.active_view.refresh
    system('powershell', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', File.join(OUT, 'shot.ps1'), File.join(OUT, "#{name}.png"), Process.pid.to_s)
  end
  def self.edges(g) = g.entities.grep(Sketchup::Edge).count { |e| e.faces.size != 2 }
  SHOT = <<~'PS'
    param($out, $id)
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing
    # Only the window of this SketchUp, never the rest of the screen.
    Add-Type 'using System; using System.Runtime.InteropServices; public struct R { public int L, T, Rt, B; } public class W { [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out R r); [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h); [DllImport("user32.dll")] public static extern bool SetProcessDPIAware(); }'
    [void][W]::SetProcessDPIAware()
    $h = (Get-Process -Id $id).MainWindowHandle
    [void][W]::SetForegroundWindow($h); Start-Sleep -Milliseconds 300
    $r = New-Object R; [void][W]::GetWindowRect($h, [ref]$r)
    $b = New-Object System.Drawing.Rectangle $r.L, $r.T, ($r.Rt - $r.L), ($r.B - $r.T)
    $i = New-Object System.Drawing.Bitmap $b.Width, $b.Height
    [System.Drawing.Graphics]::FromImage($i).CopyFromScreen($b.Location, [System.Drawing.Point]::Empty, $b.Size)
    $i.Save($out)
  PS
  def self.run
    File.write(File.join(OUT, 'shot.ps1'), SHOT)
    m = Sketchup.active_model; m.entities.clear!
    c = B::CompanyDoors; d = B::DoorDialog
    c.home = File.join(OUT, 'home'); c.folder = File.join(OUT, 'cua'); FileUtils.mkdir_p([c.home, c.folder])
    # A sample door, 900 x 2200, leaf hinged on the left and a handle on the right so that a mirror shows.
    df = m.definitions.add('Mau')
    bx = ->(x0, x1, y0, y1, z0, z1, col) { g = df.entities.add_group; f = g.entities.add_face([x0.mm, y0.mm, z0.mm], [x1.mm, y0.mm, z0.mm], [x1.mm, y1.mm, z0.mm], [x0.mm, y1.mm, z0.mm]); f.reverse! if f.normal.z < 0; f.pushpull((z1 - z0).mm); g.material = col }
    bx[0, 50, 0, 100, 0, 2200, 'Sienna']; bx[850, 900, 0, 100, 0, 2200, 'Sienna']; bx[50, 850, 0, 100, 2150, 2200, 'Sienna']; bx[50, 850, 0, 40, 0, 2150, 'BurlyWood']; bx[760, 800, -60, 0, 950, 1100, 'Black']
    df.save_as(File.join(c.folder, 'D01.skp')); m.definitions.remove(df)
    g = m.entities.add_group; g.name = 'Tuong L'
    f = g.entities.add_face([[0, 0], [6000, 0], [6000, 4000], [5800, 4000], [5800, 200], [0, 200]].map { |x, y| [x.mm, y.mm, 0] }); f.reverse! if f.normal.z < 0; f.pushpull(3000.mm)
    w = m.entities.add_group; f = w.entities.add_face([[0, 2000], [0, 6000], [-200, 6000], [-200, 2000]].map { |x, y| [x.mm, y.mm, 0] }); f.reverse! if f.normal.z < 0; f.pushpull(3000.mm)
    v = m.active_view
    v.camera = Sketchup::Camera.new([2500.mm, -7500.mm, 3800.mm], [3000.mm, 500.mm, 1000.mm], Z_AXIS)
    v.refresh
    step('stretches') { B.read_walls(g, IDENTITY).map { |x| [x[:length].round, x[:part]] } }
    wood = { 'type' => 'wood_flat', 'kind' => 'door', 'cut' => { 'width_mm' => 900, 'height_mm' => 2200, 'sill_mm' => 0 } }
    file = { 'type' => 'company_file', 'kind' => 'door', 'options' => { 'file' => 'D01.skp', 'own_mm' => [900, 2200], 'kind' => 'door' }, 'cut' => wood['cut'], 'stand' => 'floor' }
    d.instance_variable_set(:@choice, wood.dup)
    tool = B::DoorTool.new; m.select_tool(tool)
    at = ->(x, y, z) { q = v.screen_coords(Geom::Point3d.new(x.mm, y.mm, z.mm)); [q.x.to_i, q.y.to_i] }
    over = -> { o = tool.instance_variable_get(:@over); o && [o[1] && o[1].values_at(:from, :to), o[2], tool.send(:facing, o)] rescue $!.message }
    step('hover') { tool.onMouseMove(0, *at[2000, 0, 1000], v); shot('1-hover'); over.call }
    step('right') { tool.onKeyDown(39, 1, 0, v); shot('2-phim-phai'); over.call }
    step('left') { tool.onKeyDown(37, 1, 0, v); over.call }
    step('up') { tool.onKeyDown(38, 1, 0, v); shot('3-phim-len'); over.call }
    step('down') { tool.onKeyDown(40, 1, 0, v); shot('4-phim-xuong'); over.call }
    step('typed 500') { tool.onUserText('500', v); shot('5-go-500'); over.call }
    step('esc') { tool.onCancel(0, v); over.call }
    d.instance_variable_set(:@choice, file.dup)
    step('company, typed 800, Enter') { tool.onMouseMove(0, *at[2000, 0, 1000], v); tool.onUserText('800', v); tool.onReturn(v); [edges(g), g.manifold?, B.read_walls(g, IDENTITY).map { |x| x[:state][:openings].map { |o| o.values_at(:id, :from, :to) } }] }
    step('a second, click') { tool.onMouseMove(0, *at[4200, 0, 1000], v); shot('6-canh-cua-co-san'); tool.onLButtonUp(0, *at[4200, 0, 1000], v); [edges(g), g.manifold?] }
    shot('7-hai-cua')
    unit = -> { m.entities.grep(Sketchup::ComponentInstance).first }
    step('turn hinge') { m.select_tool(nil); m.selection.clear; m.selection.add(unit.call); a = unit.call.transformation.to_a.map { |x| x.round(2) }; d.send(:turn, 'hinge'); shot('8-doi-ban-le'); [a, unit.call.transformation.to_a.map { |x| x.round(2) }] }
    step('turn side') { d.send(:turn, 'side'); shot('9-doi-mat-tuong'); unit.call.transformation.to_a.map { |x| x.round(2) } }
    v.camera = Sketchup::Camera.new([13_000.mm, -4000.mm, 4500.mm], [5500.mm, 1800.mm, 1000.mm], Z_AXIS); v.refresh
    step('the short side') { m.selection.clear; t2 = B::DoorTool.new; m.select_tool(t2); t2.onMouseMove(0, *at[6000, 2200, 1000], v); shot('10-canh-ngan'); t2.onLButtonUp(0, *at[6000, 2200, 1000], v); shot('11-canh-ngan-xong'); [edges(g), g.manifold?, B.read_walls(g, IDENTITY).map { |x| x[:state][:openings].size }] }
    v.camera = Sketchup::Camera.new([3000.mm, 1500.mm, 16_000.mm], [3000.mm, 1500.mm, 0], Y_AXIS); v.refresh
    step('from above') { d.instance_variable_set(:@choice, wood.merge('hinge' => 'right')); t3 = B::DoorTool.new; m.select_tool(t3); t3.onMouseMove(0, *at[6000, 3200, 2990], v); t3.onMouseMove(0, *at[-100, 4000, 2000], v); shot('12-nhin-tu-tren'); t3.instance_variable_get(:@over) ? 'over a wall' : 'no wall under the cursor' }
    step('undo 3 doors') { m.select_tool(nil); 5.times { Sketchup.undo }; [edges(g), g.entities.grep(Sketchup::Face).size] } if g.valid?
    step('window') { d.open; 'open' }
    UI.start_timer(4, false) { shot('13-bang-cua'); note('done', true) }
  end
end
UI.start_timer(4, false) { LookDoors.step('run') { LookDoors.run; 'ended' } }
