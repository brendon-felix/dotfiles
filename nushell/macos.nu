$env.ANDROID_HOME = '~/Library/Android/sdk' | path expand
$env.ANDROID_NDK_ROOT = '~/Library/Android/sdk/ndk/27.3.13750724' | path expand
$env.ANDROID_NDK_HOME = $env.ANDROID_NDK_ROOT
$env.OPENSSL_DIR = '/opt/homebrew/opt/openssl@3'
$env.JAVA_HOME = '/Applications/Android Studio.app/Contents/jbr/Contents/Home'

# # Android
# export ANDROID_HOME=/Users/felixb/Library/Android/sdk
# export ANDROID_NDK_ROOT=/Users/felixb/Library/Android/sdk/ndk/27.3.13750724
# export PATH="$JAVA_HOME/bin:$PATH"

export def `eject installers` [] {
    if $nu.os-info.name != "macos" {
        error make -u { msg: "Eject installers only supported on macOS" }
    }
    let installers = sys disks | where type == hfs | get mount
    for installer in $installers {
        diskutil unmount $installer
    }
}


# Keep the Mac awake in a background job (until `unawake`), or for a duration, e.g. `awake 2hr`
export def awake [duration?: duration] {
    if $nu.os-info.name != "macos" {
        error make -u { msg: "awake only supported on macOS" }
    }
    if (job list | where description == "awake" | is-not-empty) {
        print "awake is already running"
        return
    }
    let args = if $duration == null { [] } else { [-t ($duration / 1sec | into int)] }
    let id = job spawn --description "awake" { ^caffeinate -dimsu ...$args }
    print $"Keeping the Mac awake \(job ($id)\). Stop with `unawake`."
}

# Stop the background `awake` job and let the Mac sleep
export def unawake [] {
    let jobs = job list | where description == "awake"
    if ($jobs | is-empty) {
        print "awake is not running"
        return
    }
    $jobs | each { job kill $in.id } | ignore
    print "Stopped awake; the Mac can sleep again."
}

alias `update metal` = xcodebuild -downloadComponent MetalToolChain
