/// Who this build is and where its releases come from. Compiled in, because agents can write the
/// checkout's own config. An add-on build that installs as another app replaces this file and
/// Info.plist together (a test keeps their bundle ids equal).
enum BuildIdentity {
    static let bundleID = "io.github.jan-arn.keyling"
    /// The GitHub repository the updater reads releases from, as `owner/name`.
    static let releaseRepo = "Jan-ARN/keyling"
}
