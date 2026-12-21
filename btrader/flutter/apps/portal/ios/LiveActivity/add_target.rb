# Adds the trade P/L Live Activity to the Xcode project at build time (Codemagic, only when LIVE_ACTIVITY=true):
#   - a LiveActivity widget extension target (com.burjexprime.mobile.LiveActivity, iOS 16.1+) embedded in the app
#   - BxTradeAttributes.swift and BxLiveActivityBridge.swift compiled into the app (Runner)
#   - ActivityKit weak-linked in the app, so it still opens on iOS 15 (no Live Activity there)
# The committed project is never changed: a build without the switch is exactly as before.
#
#   ruby ios/LiveActivity/add_target.rb <version> <build number>
require 'xcodeproj'

version = ARGV[0] or abort('usage: add_target.rb <version> <build number>')
build = ARGV[1] or abort('usage: add_target.rb <version> <build number>')

ios_dir = File.expand_path('..', __dir__)
project = Xcodeproj::Project.open(File.join(ios_dir, 'Runner.xcodeproj'))
if project.targets.any? { |t| t.name == 'LiveActivity' }
  puts 'LiveActivity target already in the project'
  exit 0
end
runner = project.targets.find { |t| t.name == 'Runner' } or abort('no Runner target')

ext = project.new_target(:app_extension, 'LiveActivity', :ios, '16.1', nil, :swift)

group = project.main_group.new_group('LiveActivity', 'LiveActivity')
attributes = group.new_reference('BxTradeAttributes.swift')
widget = group.new_reference('BxLiveActivity.swift')
bridge = group.new_reference('BxLiveActivityBridge.swift')
assets = group.new_reference('Assets.xcassets')
group.new_reference('Info.plist')

ext.add_file_references([attributes, widget])
ext.add_resources([assets])
runner.add_file_references([attributes, bridge])
ext.add_system_frameworks(%w[WidgetKit SwiftUI ActivityKit])

# Every configuration the app has (Debug / Release / Profile), each with the same settings.
runner.build_configurations.each do |rc|
  ec = ext.build_configurations.find { |c| c.name == rc.name } || ext.add_build_configuration(rc.name, rc.type)
  s = ec.build_settings
  s['PRODUCT_BUNDLE_IDENTIFIER'] = 'com.burjexprime.mobile.LiveActivity'
  s['PRODUCT_NAME'] = '$(TARGET_NAME)'
  s['INFOPLIST_FILE'] = 'LiveActivity/Info.plist'
  s['GENERATE_INFOPLIST_FILE'] = 'NO'
  s['MARKETING_VERSION'] = version
  s['CURRENT_PROJECT_VERSION'] = build
  s['IPHONEOS_DEPLOYMENT_TARGET'] = '16.1'
  s['TARGETED_DEVICE_FAMILY'] = '1,2'
  s['SWIFT_VERSION'] = '5.0'
  s['SKIP_INSTALL'] = 'YES'
  s['APPLICATION_EXTENSION_API_ONLY'] = 'YES'
  s['DEVELOPMENT_TEAM'] = '549WP6843N'
  s['ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME'] = ''
  s['LD_RUNPATH_SEARCH_PATHS'] = ['$(inherited)', '@executable_path/Frameworks', '@executable_path/../../Frameworks']
  s['SWIFT_OPTIMIZATION_LEVEL'] = rc.name == 'Debug' ? '-Onone' : '-O'
end

# The app: weak-link ActivityKit (absent before iOS 16.1).
runner.build_configurations.each do |rc|
  flags = rc.build_settings['OTHER_LDFLAGS']
  flags = flags.nil? ? ['$(inherited)'] : Array(flags)
  rc.build_settings['OTHER_LDFLAGS'] = flags + ['-weak_framework', 'ActivityKit'] unless flags.include?('ActivityKit')
end

# Embed the extension in the app. Placed before Flutter's "Thin Binary" script, or Xcode reports a dependency cycle.
runner.add_dependency(ext)
embed = runner.new_copy_files_build_phase('Embed Foundation Extensions')
embed.symbol_dst_subfolder_spec = :plug_ins
file = embed.add_file_reference(ext.product_reference, true)
file.settings = { 'ATTRIBUTES' => ['RemoveHeadersOnCopy'] }
phases = runner.build_phases
phases.delete(embed)
thin = phases.index { |p| p.respond_to?(:name) && p.name == 'Thin Binary' }
phases.insert(thin || phases.length, embed)

project.save
puts "LiveActivity target added (#{version} / #{build})"
