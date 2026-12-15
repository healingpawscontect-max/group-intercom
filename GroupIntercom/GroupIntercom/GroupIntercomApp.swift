import SwiftUI

@main
struct GroupIntercomApp: App {
    @StateObject private var viewModel = IntercomViewModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(viewModel)
                .preferredColorScheme(.dark)
        }
    }
}
