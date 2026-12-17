//
//  MoectApp.swift
//  Moect
//

import SwiftUI

@main
struct MoectApp: App {
    @StateObject private var app = AppModel()
    @StateObject private var jobs = JobCenter.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(app)
                .environmentObject(jobs)
                .tint(Color(red: 0.03, green: 0.72, blue: 0.38))
        }
    }
}
