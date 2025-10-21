//
//  tangleApp.swift
//  tangle
//
//  Created by Miles Goscha on 5/20/25.
//

import SwiftUI
import FirebaseCore

class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey : Any]? = nil) -> Bool {
        FirebaseApp.configure()
        return true
    }
}

@main
struct tangleApp: App {
    // Register app delegate for Firebase setup
    @UIApplicationDelegateAdaptor(AppDelegate.self) var delegate
    
    let persistenceController = PersistenceController.shared
    @State private var pendingInviteCode: String?

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(\.managedObjectContext, persistenceController.container.viewContext)
                .onOpenURL { url in
                    handleIncomingURL(url)
                }
                .onAppear {
                    // Handle any pending invite code
                    if let inviteCode = pendingInviteCode {
                        handleInviteCode(inviteCode)
                        pendingInviteCode = nil
                    }
                }
        }
    }
    
    private func handleIncomingURL(_ url: URL) {
        print("=== URL RECEIVED ===")
        print("Full URL: \(url)")
        print("Scheme: \(url.scheme ?? "nil")")
        print("Host: \(url.host ?? "nil")")
        print("Path: \(url.path)")
        print("Path components: \(url.pathComponents)")
        
        // Handle custom URL scheme: tangle://join/ABC12345
        if url.scheme == "tangle" && url.host == "join" {
            let inviteCode = url.pathComponents.last ?? ""
            print("🔗 Custom URL scheme detected")
            print("📝 Extracted invite code: '\(inviteCode)'")
            
            if !inviteCode.isEmpty {
                pendingInviteCode = inviteCode
                handleInviteCode(inviteCode)
            } else {
                print("❌ Empty invite code from URL")
            }
        }
        
        // Handle universal links: https://tangle.app/join/ABC12345
        if url.host == "tangle.app" && url.pathComponents.contains("join") {
            if let inviteCode = url.pathComponents.last {
                print("🌐 Universal link detected")
                print("📝 Extracted invite code: '\(inviteCode)'")
                pendingInviteCode = inviteCode
                handleInviteCode(inviteCode)
            }
        }
        
        print("=== END URL PROCESSING ===")
    }
    
    private func handleInviteCode(_ inviteCode: String) {
        print("=== HANDLE INVITE CODE ===")
        print("📨 About to post notification for invite code: \(inviteCode)")
        
        // Post notification that ContentView can listen for
        NotificationCenter.default.post(
            name: NSNotification.Name("ProcessInviteCode"),
            object: nil,
            userInfo: ["inviteCode": inviteCode]
        )
        
        print("✅ Notification posted successfully")
        print("=== END HANDLE INVITE CODE ===")
    }
}
