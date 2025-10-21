//
//  FirebaseAuthService.swift
//  tangle
//
//  Created by Miles Goscha on 5/28/25.
//

import Foundation
import FirebaseAuth
import AuthenticationServices
import CryptoKit
import FirebaseFirestore

class FirebaseAuthService: NSObject, ObservableObject {
    @Published var user: User?
    @Published var isAuthenticated = false
    
    private var currentNonce: String?
    private var db = Firestore.firestore()
    private var authStateListener: AuthStateDidChangeListenerHandle?
    
    override init() {
        super.init()
        
        // Listen for auth state changes
        authStateListener = Auth.auth().addStateDidChangeListener { [weak self] _, user in
            self?.isAuthenticated = user != nil
            if let user = user {
                self?.fetchOrCreateFirestoreUser(firebaseUser: user)
            } else {
                self?.user = nil
            }
        }
    }
    
    deinit {
        // Remove the listener when the service is deallocated
        if let listener = authStateListener {
            Auth.auth().removeStateDidChangeListener(listener)
        }
    }
    
    // MARK: - Sign in with Apple
    
    func startSignInWithAppleFlow() -> ASAuthorizationAppleIDRequest {
        let nonce = randomNonceString()
        currentNonce = nonce
        let appleIDProvider = ASAuthorizationAppleIDProvider()
        let request = appleIDProvider.createRequest()
        request.requestedScopes = [.fullName, .email]
        request.nonce = sha256(nonce)
        return request
    }
    
    func signInWithApple(authorization: ASAuthorization) async throws {
        guard let appleIDCredential = authorization.credential as? ASAuthorizationAppleIDCredential,
              let nonce = currentNonce,
              let appleIDToken = appleIDCredential.identityToken,
              let idTokenString = String(data: appleIDToken, encoding: .utf8) else {
            throw AuthError.invalidCredential
        }
        
        // Create Firebase credential
        let credential = OAuthProvider.appleCredential(withIDToken: idTokenString,
                                                      rawNonce: nonce,
                                                      fullName: appleIDCredential.fullName)
        
        // Sign in with Firebase
        let authResult = try await Auth.auth().signIn(with: credential)
        
        // Create or update user in Firestore
        await createOrUpdateFirestoreUser(
            firebaseUser: authResult.user,
            fullName: appleIDCredential.fullName,
            email: appleIDCredential.email
        )
    }
    
    // MARK: - Firestore User Management
    
    private func fetchOrCreateFirestoreUser(firebaseUser: FirebaseAuth.User) {
        Task {
            do {
                let userRef = db.collection("users").document(firebaseUser.uid)
                let document = try await userRef.getDocument()
                
                if document.exists {
                    // User exists, fetch and update local user
                    if let userData = try? document.data(as: FirestoreUser.self) {
                        print("🔍 Found existing Firestore user: '\(userData.name)' for UID: \(firebaseUser.uid)")
                        await MainActor.run {
                            self.user = userData.toLocalUser()
                        }
                    }
                } else {
                    // New user, create in Firestore using Firebase displayName (which contains name from first Apple Sign-In)
                    print("📝 Creating new Firestore user for UID: \(firebaseUser.uid)")
                    await createOrUpdateFirestoreUser(firebaseUser: firebaseUser, fullName: nil, email: nil)
                }
            } catch {
                print("Error fetching user: \(error)")
            }
        }
    }
    
    private func createOrUpdateFirestoreUser(firebaseUser: FirebaseAuth.User, fullName: PersonNameComponents?, email: String?) async {
        // Construct full name from Apple Sign-In components
        let fullNameString: String = {
            if let fullName = fullName {
                let firstName = fullName.givenName ?? ""
                let lastName = fullName.familyName ?? ""
                let combined = [firstName, lastName].filter { !$0.isEmpty }.joined(separator: " ")
                if !combined.isEmpty {
                    print("🍎 Using Apple Sign-In name: '\(combined)'")
                    return combined
                }
            }
            
            if let displayName = firebaseUser.displayName {
                print("🔥 Using Firebase displayName: '\(displayName)'")
                return displayName
            }
            
            print("⚠️ No name available, using fallback: 'User'")
            return "User"
        }()
        
        let firestoreUser = FirestoreUser(
            id: firebaseUser.uid,
            name: fullNameString,
            email: email ?? firebaseUser.email,
            appleID: firebaseUser.uid,
            createdAt: Date(),
            status: "active"
        )
        
        print("🔍 Creating/updating Firestore user with name: '\(fullNameString)' for UID: \(firebaseUser.uid)")
        
        do {
            try await db.collection("users").document(firebaseUser.uid).setData(firestoreUser.toDictionary(), merge: true)
            
            await MainActor.run {
                self.user = firestoreUser.toLocalUser()
            }
        } catch {
            print("Error creating/updating user: \(error)")
        }
    }
    
    // MARK: - Current User UID
    
    var currentUserUID: String? {
        return Auth.auth().currentUser?.uid
    }
    
    // MARK: - Sign Out
    
    func signOut() throws {
        try Auth.auth().signOut()
    }
    
    // MARK: - Helper Functions
    
    private func randomNonceString(length: Int = 32) -> String {
        precondition(length > 0)
        var randomBytes = [UInt8](repeating: 0, count: length)
        let errorCode = SecRandomCopyBytes(kSecRandomDefault, randomBytes.count, &randomBytes)
        if errorCode != errSecSuccess {
            fatalError("Unable to generate nonce. SecRandomCopyBytes failed with OSStatus \(errorCode)")
        }
        
        let charset: [Character] = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVXYZabcdefghijklmnopqrstuvwxyz-._")
        let nonce = randomBytes.map { byte in
            String(charset[Int(byte) % charset.count])
        }.joined()
        return nonce
    }
    
    private func sha256(_ input: String) -> String {
        let inputData = Data(input.utf8)
        let hashedData = SHA256.hash(data: inputData)
        let hashString = hashedData.compactMap { byte in
            String(format: "%02x", byte)
        }.joined()
        return hashString
    }
}

// MARK: - Error Types

enum AuthError: Error {
    case invalidCredential
    case userNotFound
}

// MARK: - Firestore User Model

struct FirestoreUser: Codable {
    let id: String
    let name: String
    let email: String?
    let appleID: String
    let createdAt: Date
    let status: String
    
    func toLocalUser() -> User {
        // This will need to be adapted based on your Core Data User model
        // For now, returning a placeholder
        return User()
    }
    
    func toDictionary() -> [String: Any] {
        return [
            "id": id,
            "name": name,
            "email": email ?? "",
            "appleID": appleID,
            "createdAt": Timestamp(date: createdAt),
            "status": status
        ]
    }
} 