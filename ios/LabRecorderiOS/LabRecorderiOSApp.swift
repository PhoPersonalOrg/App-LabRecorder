import SwiftUI
import LabRecorderiOSFeature

@main
struct LabRecorderiOSApp: App {
    @State private var dropboxUploader = DropboxRecordingUploader()

    init() {
        DropboxRecordingUploader.setupFromInfoPlist()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(dropboxUploader)
                .onOpenURL { url in
                    _ = dropboxUploader.handleRedirectURL(url)
                }
        }
    }
}
