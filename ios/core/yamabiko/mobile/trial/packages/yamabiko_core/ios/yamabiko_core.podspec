# The plugin as a pod. The Go framework is not in the repository: it is built
# from package mobile with gomobile and put in yamabiko_core/Frameworks before
# the application is built (see mobile/README.md).
Pod::Spec.new do |s|
  s.name             = 'yamabiko_core'
  s.version          = '0.1.0'
  s.summary          = "yamabiko's proxy mode behind a method channel."
  s.description      = "The Go framework built from yamabiko's package mobile, and the method channel that calls it."
  s.homepage         = 'https://github.com/AFK-in-RL/yamabiko'
  s.license          = { :file => '../LICENSE' }
  s.author           = { 'AFK-in-RL' => 'https://github.com/AFK-in-RL' }
  s.source           = { :path => '.' }
  s.source_files     = 'yamabiko_core/Sources/yamabiko_core/**/*.swift'
  s.vendored_frameworks = 'yamabiko_core/Frameworks/Yamabiko.xcframework'
  s.libraries        = 'resolv'
  s.dependency 'Flutter'
  s.platform = :ios, '15.0'
  s.static_framework = true

  # Flutter.framework does not contain a i386 slice.
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES', 'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386' }
  s.swift_version = '5.0'
end
