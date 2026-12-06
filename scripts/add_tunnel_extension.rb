# Adds the PacketTunnel app extension target to the Flutter-generated Runner project.
# Usage: ruby add_tunnel_extension.rb path/to/ios/Runner.xcodeproj
require 'xcodeproj'

project = Xcodeproj::Project.open(ARGV.fetch(0))
app = project.targets.find { |t| t.name == 'Runner' } or abort 'Runner target not found'
abort 'PacketTunnel already added' if project.targets.any? { |t| t.name == 'PacketTunnel' }

app_id = app.build_configurations.first.build_settings['PRODUCT_BUNDLE_IDENTIFIER']

ext = project.new_target(:app_extension, 'PacketTunnel', :ios, '15.0', nil, :swift)
group = project.main_group.new_group('PacketTunnel', 'PacketTunnel')
ext_dir = File.join(File.dirname(project.path), 'PacketTunnel')
swift = Dir.children(ext_dir).select { |f| f.end_with?('.swift') }.sort
ext.add_file_references(swift.map { |f| group.new_file(f) })
group.new_file('Info.plist')
group.new_file('PacketTunnel.entitlements')

# sing-box core (static framework built by gomobile): link only, no embedding.
libbox = group.new_file('Libbox.xcframework')
ext.frameworks_build_phase.add_file_reference(libbox, true)

ne = project.frameworks_group.new_file('System/Library/Frameworks/NetworkExtension.framework', :sdk_root)
ext.frameworks_build_phase.add_file_reference(ne, true)

ext.build_configurations.each do |c|
  s = c.build_settings
  s['PRODUCT_BUNDLE_IDENTIFIER'] = "#{app_id}.PacketTunnel"
  s['PRODUCT_NAME'] = '$(TARGET_NAME)'
  s['INFOPLIST_FILE'] = 'PacketTunnel/Info.plist'
  s['GENERATE_INFOPLIST_FILE'] = 'NO'
  s['CODE_SIGN_ENTITLEMENTS'] = 'PacketTunnel/PacketTunnel.entitlements'
  s['SWIFT_VERSION'] = '5.0'
  s['IPHONEOS_DEPLOYMENT_TARGET'] = '15.0'
  s['OTHER_LDFLAGS'] = ['$(inherited)', '-lresolv']
  s['FRAMEWORK_SEARCH_PATHS'] = ['$(inherited)', '$(PROJECT_DIR)/PacketTunnel']
  s['ENABLE_BITCODE'] = 'NO'
  s['TARGETED_DEVICE_FAMILY'] = '1,2'
  s['SKIP_INSTALL'] = 'YES'
  s['CODE_SIGNING_ALLOWED'] = 'NO'
  s['LD_RUNPATH_SEARCH_PATHS'] = ['$(inherited)', '@executable_path/Frameworks', '@executable_path/../../Frameworks']
end

app.add_dependency(ext)
embed = app.new_copy_files_build_phase('Embed App Extensions')
embed.symbol_dst_subfolder_spec = :plug_ins
embed.add_file_reference(ext.product_reference, true).settings = { 'ATTRIBUTES' => ['RemoveHeadersOnCopy'] }

# Put the embed phase before Flutter's "Thin Binary" script to avoid a build cycle.
phases = app.build_phases
phases.delete(embed)
anchor = phases.index { |p| p.respond_to?(:name) && p.name == 'Thin Binary' } || phases.length
phases.insert(anchor, embed)

app.build_configurations.each do |c|
  c.build_settings['CODE_SIGN_ENTITLEMENTS'] = 'Runner/Runner.entitlements'
end

project.save
puts "Added PacketTunnel (#{app_id}.PacketTunnel)"
