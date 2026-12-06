# Adds the Shasha TV-cast code to the VLC source tree.
# Run from inside the VLC checkout: ruby ../vlc-patches/apply.rb ../Shasha
require 'fileutils'
require 'xcodeproj'

shasha = File.expand_path(ARGV[0] || '../Shasha')
patches = File.expand_path(__dir__)
dest = 'Sources/ShashaCast'
FileUtils.mkdir_p(dest)

files = Dir[File.join(shasha, 'Net', '*.swift')] +
        [File.join(shasha, 'Model', 'KeepAlive.swift'), File.join(patches, 'ShashaCast.swift')]
files.each { |f| FileUtils.cp(f, dest) }

proj = Xcodeproj::Project.open('VLC.xcodeproj')
target = proj.targets.find { |t| t.name == 'VLC-iOS-no-watch' } or abort 'target not found'
group = proj.main_group.new_group('ShashaCast', dest)
refs = files.map { |f| group.new_reference(File.basename(f)) }
target.add_file_references(refs)
proj.save
puts "Added #{refs.size} files to #{target.name}"

# Put the TV button in the player's top bar, next to AirPlay.
bar = 'Sources/Playback/Player/VideoPlayer-iOS/Subviews/MediaNavigationBar.swift'
src = File.read(bar)
old = '[favoriteButton, queueButton, airplayRoutePickerView, deviceButton]'
abort "pattern not found in #{bar}" unless src.include?(old)
src.sub!(old, '[favoriteButton, queueButton, ShashaCast.makeButton(), airplayRoutePickerView, deviceButton]')
File.write(bar, src)
puts 'Patched MediaNavigationBar'
