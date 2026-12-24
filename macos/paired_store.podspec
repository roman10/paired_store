#
# To learn more about a Podspec see http://guides.cocoapods.org/syntax/podspec.html.
# Run `pod lib lint paired_store.podspec` to validate before publishing.
#
Pod::Spec.new do |s|
  s.name             = 'paired_store'
  s.version          = '0.1.0-dev.1'
  s.summary          = 'Pair devices by QR code and share one file store over local Wi-Fi.'
  s.description      = 'The native part: Bonjour and the addresses of this device.'
  s.homepage         = 'https://github.com/roman10/paired_store'
  s.license          = { :file => '../LICENSE' }
  s.author           = 'The paired_store authors'

  s.source           = { :path => '.' }
  s.source_files = 'paired_store/Sources/paired_store/**/*'


  s.dependency 'FlutterMacOS'

  s.platform = :osx, '10.11'
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES' }
  s.swift_version = '5.0'
end
