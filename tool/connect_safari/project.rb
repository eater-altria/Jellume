# Generates only the XCUITest bundle in the caller's disposable directory.
require 'xcodeproj'

name = 'JellumeSafariCheck'
project = Xcodeproj::Project.new("#{name}.xcodeproj")
target = project.new_target(:ui_test_bundle, name, :ios, '16.4')
target.add_file_references([project.new_file('SafariCheck.m')])
target.build_configurations.each do |configuration|
  configuration.build_settings.merge!(
    'PRODUCT_BUNDLE_IDENTIFIER' => 'app.altriayu.jellume.SafariCheck',
    'PRODUCT_NAME' => '$(TARGET_NAME)',
    'GENERATE_INFOPLIST_FILE' => 'YES',
    'CLANG_ENABLE_OBJC_ARC' => 'YES',
    'CLANG_ENABLE_MODULES' => 'YES',
    'SUPPORTED_PLATFORMS' => 'iphonesimulator',
    'TARGETED_DEVICE_FAMILY' => '1',
    'CODE_SIGNING_ALLOWED' => 'YES'
  )
end
project.save
scheme = Xcodeproj::XCScheme.new
scheme.configure_with_targets(nil, target)
scheme.save_as(project.path, name, true)
