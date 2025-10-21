//
//  FirestoreService.swift
//  tangle
//
//  Created by Miles Goscha on 5/28/25.
//

import Foundation
import FirebaseFirestore
import FirebaseAuth
import CoreData

class FirestoreService: ObservableObject {
    private let db = Firestore.firestore()
    
    // Temporary mapping to store Firestore ID for each CoreData prompt
    private var promptIdMapping: [UUID: String] = [:]
    
    // MARK: - Journal Entries
    
    func saveJournalEntry(_ entry: JournalEntry, for userId: String) async throws {
        // Find the Firestore prompt ID by matching prompt text
        let promptId: String? = {
            guard let prompt = entry.prompt, let promptText = prompt.text else { return nil }
            
            // First try the mapping cache
            if let coreDataId = prompt.id,
               let firestoreId = promptIdMapping[coreDataId] {
                print("✅ Using cached Firestore prompt ID: \(firestoreId)")
                return firestoreId
            }
            
            // If no mapping available, we need to fetch the prompt by text from Firestore
            // For now, we'll use a temporary solution and improve this async
            print("⚠️ No prompt ID mapping found for CoreData prompt: \(promptText)")
            return prompt.id?.uuidString // Fallback to CoreData UUID
        }()
        
        let entryData: [String: Any] = [
            "id": entry.id?.uuidString ?? UUID().uuidString,
            "content": entry.content ?? "",
            "createdAt": Timestamp(date: entry.createdAt ?? Date()),
            "userId": userId,
            "title": entry.title ?? "",
            "updatedAt": Timestamp(date: entry.updatedAt ?? Date()),
            "promptId": promptId as Any,
            "promptText": entry.prompt?.text as Any // Add prompt text for fallback matching
        ]
        
        try await db.collection("users").document(userId)
            .collection("journalEntries")
            .document(entryData["id"] as! String)
            .setData(entryData)
        
        print("💾 Saved journal entry with promptId: \(promptId ?? "nil"), promptText: \(entry.prompt?.text ?? "nil")")
        
        // SPECIFIC DEBUG: Check for the problematic prompt
        if entry.prompt?.text == "What's something you're grateful for today?" {
            print("🔍 SAVING GRATEFUL PROMPT ENTRY:")
            print("  Entry ID: \(entry.id?.uuidString ?? "nil")")
            print("  Prompt text: '\(entry.prompt?.text ?? "nil")'")
            print("  Prompt ID (saved): \(promptId ?? "nil")")
            print("  CoreData prompt ID: \(entry.prompt?.id?.uuidString ?? "nil")")
            if let coreDataId = entry.prompt?.id, let mapping = promptIdMapping[coreDataId] {
                print("  Found mapping: CoreData \(coreDataId) → Firestore \(mapping)")
            } else {
                print("  No mapping found for CoreData prompt ID")
            }
        }
    }
    
    func fetchJournalEntries(for userId: String) async throws -> [FirestoreJournalEntry] {
        let snapshot = try await db.collection("users").document(userId)
            .collection("journalEntries")
            .order(by: "createdAt", descending: true)
            .getDocuments()
        
        let entries = snapshot.documents.compactMap { document in
            try? document.data(as: FirestoreJournalEntry.self)
        }
        
        // SPECIFIC DEBUG: Check for the problematic prompt in fetched entries
        let gratefulEntries = entries.filter { $0.promptText == "What's something you're grateful for today?" }
        if !gratefulEntries.isEmpty {
            print("🔍 FETCHED GRATEFUL ENTRIES:")
            for entry in gratefulEntries {
                print("  Entry ID: \(entry.id)")
                print("  Prompt text: '\(entry.promptText ?? "nil")'")
                print("  Prompt ID: '\(entry.promptId ?? "nil")'")
                print("  Created: \(entry.createdAt)")
            }
        }
        
        return entries
    }
    
    func deleteJournalEntry(entryId: String, for userId: String) async throws {
        try await db.collection("users").document(userId)
            .collection("journalEntries")
            .document(entryId)
            .delete()
    }
    
    // Fetch entries for a specific prompt by a specific user
    func fetchJournalEntries(for userId: String, promptId: String) async throws -> [FirestoreJournalEntry] {
        let snapshot = try await db.collection("users").document(userId)
            .collection("journalEntries")
            .whereField("promptId", isEqualTo: promptId)
            .order(by: "createdAt", descending: true)
            .getDocuments()
        
        return snapshot.documents.compactMap { document in
            try? document.data(as: FirestoreJournalEntry.self)
        }
    }
    
    // Fetch all entries for a specific prompt across all users (admin/analytics use)
    func fetchAllEntriesForPrompt(promptId: String) async throws -> [FirestoreJournalEntry] {
        // This requires a collection group query to search across all users' journal entries
        let snapshot = try await db.collectionGroup("journalEntries")
            .whereField("promptId", isEqualTo: promptId)
            .order(by: "createdAt", descending: true)
            .getDocuments()
        
        return snapshot.documents.compactMap { document in
            try? document.data(as: FirestoreJournalEntry.self)
        }
    }
    
    // Get response count for a specific prompt (admin analytics)
    func getPromptResponseCount(promptId: String) async throws -> Int {
        let snapshot = try await db.collectionGroup("journalEntries")
            .whereField("promptId", isEqualTo: promptId)
            .getDocuments()
        
        return snapshot.documents.count
    }
    
    // MARK: - Tangle Permissions
    
    func saveTanglePermission(_ permission: TanglePermission) async throws {
        guard let permissionId = permission.id?.uuidString else {
            throw NSError(domain: "FirestoreService", code: 400, userInfo: [NSLocalizedDescriptionKey: "Invalid permission ID"])
        }
        
        // Use Firebase UIDs from appleID field instead of Core Data UUIDs
        guard let grantedByFirebaseUID = permission.grantedBy?.appleID,
              let grantedToFirebaseUID = permission.grantedTo?.appleID else {
            throw NSError(domain: "FirestoreService", code: 400, userInfo: [NSLocalizedDescriptionKey: "Users must have Firebase UIDs (appleID) set"])
        }
        
        let permissionData: [String: Any] = [
            "id": permissionId,
            "grantedBy": grantedByFirebaseUID,
            "grantedTo": grantedToFirebaseUID,
            "createdAt": Timestamp(date: permission.createdAt ?? Date()),
            "isActive": true
        ]
        
        // Create main permission document
        try await db.collection("permissions").document(permissionId).setData(permissionData)
        
        // Add to grantor's granted permissions subcollection
        try await db.collection("users").document(grantedByFirebaseUID)
            .collection("grantedPermissions")
            .document(permissionId)
            .setData(["permissionId": permissionId, "recipientId": grantedToFirebaseUID, "isActive": true])
        
        // Add to recipient's received permissions subcollection
        try await db.collection("users").document(grantedToFirebaseUID)
            .collection("receivedPermissions")
            .document(permissionId)
            .setData(["permissionId": permissionId, "grantorId": grantedByFirebaseUID, "isActive": true])
        
        print("Successfully synced TanglePermission \(permissionId) to Firestore using Firebase UIDs: \(grantedByFirebaseUID) → \(grantedToFirebaseUID)")
    }
    
    func createTanglePermission(from userId: String, to recipientId: String) async throws {
        // First check if an existing permission (active or inactive) already exists
        let existingPermissions = try await db.collection("permissions")
            .whereField("grantedBy", isEqualTo: userId)
            .whereField("grantedTo", isEqualTo: recipientId)
            .getDocuments()
        
        if let existingDoc = existingPermissions.documents.first {
            // Reactivate the existing permission instead of creating a new one
            let permissionId = existingDoc.documentID
            
            try await db.collection("permissions").document(permissionId).updateData([
                "isActive": true,
                "createdAt": Timestamp(date: Date()) // Update timestamp for re-grant
            ])
            
            // Update subcollections
            try await db.collection("users").document(userId)
                .collection("grantedPermissions")
                .document(permissionId)
                .setData(["permissionId": permissionId, "recipientId": recipientId, "isActive": true])
            
            try await db.collection("users").document(recipientId)
                .collection("receivedPermissions")
                .document(permissionId)
                .setData(["permissionId": permissionId, "grantorId": userId, "isActive": true])
            
            print("Reactivated existing permission: \(permissionId)")
        } else {
            // Create new permission if none exists
        let permissionId = UUID().uuidString
        let permissionData: [String: Any] = [
            "id": permissionId,
            "grantedBy": userId,
            "grantedTo": recipientId,
            "createdAt": Timestamp(date: Date()),
            "isActive": true
        ]
        
        // Create permission document
        try await db.collection("permissions").document(permissionId).setData(permissionData)
        
        // Add to user's granted permissions
        try await db.collection("users").document(userId)
            .collection("grantedPermissions")
            .document(permissionId)
                .setData(["permissionId": permissionId, "recipientId": recipientId, "isActive": true])
        
        // Add to recipient's received permissions
        try await db.collection("users").document(recipientId)
            .collection("receivedPermissions")
            .document(permissionId)
                .setData(["permissionId": permissionId, "grantorId": userId, "isActive": true])
            
            print("Created new permission: \(permissionId)")
        }
    }
    
    func fetchTanglePermissions(for userId: String) async throws -> [FirestoreTanglePermission] {
        // Fetch permissions where user is the grantor AND permission is active
        let grantedSnapshot = try await db.collection("permissions")
            .whereField("grantedBy", isEqualTo: userId)
            .whereField("isActive", isEqualTo: true)
            .getDocuments()
        
        // Fetch permissions where user is the recipient AND permission is active
        let receivedSnapshot = try await db.collection("permissions")
            .whereField("grantedTo", isEqualTo: userId)
            .whereField("isActive", isEqualTo: true)
            .getDocuments()
        
        let grantedPermissions = grantedSnapshot.documents.compactMap { document in
            try? document.data(as: FirestoreTanglePermission.self)
        }
        
        let receivedPermissions = receivedSnapshot.documents.compactMap { document in
            try? document.data(as: FirestoreTanglePermission.self)
        }
        
        return grantedPermissions + receivedPermissions
    }
    
    func fetchAllTanglePermissions(for userId: String) async throws -> [FirestoreTanglePermission] {
        // Fetch ALL permissions where user is the grantor (both active and inactive)
        let grantedSnapshot = try await db.collection("permissions")
            .whereField("grantedBy", isEqualTo: userId)
            .getDocuments()
        
        // Fetch ALL permissions where user is the recipient (both active and inactive)
        let receivedSnapshot = try await db.collection("permissions")
            .whereField("grantedTo", isEqualTo: userId)
            .getDocuments()
        
        let grantedPermissions = grantedSnapshot.documents.compactMap { document in
            try? document.data(as: FirestoreTanglePermission.self)
        }
        
        let receivedPermissions = receivedSnapshot.documents.compactMap { document in
            try? document.data(as: FirestoreTanglePermission.self)
        }
        
        return grantedPermissions + receivedPermissions
    }
    
    func deleteTanglePermission(permissionId: String, grantedByFirebaseUID: String, grantedToFirebaseUID: String) async throws {
        // Instead of deleting, mark permission as inactive (soft delete)
        try await db.collection("permissions").document(permissionId).updateData([
            "isActive": false
        ])
        
        // Also update the subcollections to mark as inactive
        try await db.collection("users").document(grantedByFirebaseUID)
            .collection("grantedPermissions")
            .document(permissionId)
            .updateData(["isActive": false])
        
        try await db.collection("users").document(grantedToFirebaseUID)
            .collection("receivedPermissions")
            .document(permissionId)
            .updateData(["isActive": false])
        
        print("Successfully marked permission as inactive: \(permissionId)")
    }
    
    // Check if a specific permission exists between two users AND is active
    func checkPermissionExists(currentUserFirebaseUID: String, tangleOwnerFirebaseUID: String) async throws -> Bool {
        let snapshot = try await db.collection("permissions")
            .whereField("grantedBy", isEqualTo: tangleOwnerFirebaseUID)
            .whereField("grantedTo", isEqualTo: currentUserFirebaseUID)
            .whereField("isActive", isEqualTo: true)
            .getDocuments()
        
        return !snapshot.documents.isEmpty
    }
    
    // Check if a permission exists between two users (regardless of active status)
    func checkPermissionExistsAnyStatus(currentUserFirebaseUID: String, tangleOwnerFirebaseUID: String) async throws -> Bool {
        let snapshot = try await db.collection("permissions")
            .whereField("grantedBy", isEqualTo: tangleOwnerFirebaseUID)
            .whereField("grantedTo", isEqualTo: currentUserFirebaseUID)
            .getDocuments()
        
        return !snapshot.documents.isEmpty
    }
    
    // MARK: - Pending Invitations (One-Time Use Tokens)
    
    func createPendingInvitation(grantedBy: String) async throws -> String {
        let tokenId = UUID().uuidString
        let expirationTime = Date().addingTimeInterval(24 * 60 * 60) // 24 hours from now
        
        let invitationData: [String: Any] = [
            "id": tokenId,
            "grantedBy": grantedBy,
            "createdAt": Timestamp(date: Date()),
            "expiresAt": Timestamp(date: expirationTime),
            "used": false,
            "usedBy": NSNull(),
            "usedAt": NSNull()
        ]
        
        try await db.collection("pendingInvitations").document(tokenId).setData(invitationData)
        
        print("✅ Created pending invitation token: \(tokenId) for user: \(grantedBy)")
        return tokenId
    }
    
    func validateAndConsumePendingInvitation(tokenId: String, usedBy: String) async throws -> String? {
        let docRef = db.collection("pendingInvitations").document(tokenId)
        
        let result = try await db.runTransaction { (transaction, errorPointer) -> String? in
            let document: DocumentSnapshot
            do {
                document = try transaction.getDocument(docRef)
            } catch let fetchError as NSError {
                errorPointer?.pointee = fetchError
                return nil
            }
            
            guard document.exists,
                  let data = document.data(),
                  let grantedBy = data["grantedBy"] as? String,
                  let used = data["used"] as? Bool,
                  let expiresAt = data["expiresAt"] as? Timestamp else {
                print("❌ Invalid or missing invitation token: \(tokenId)")
                return nil
            }
            
            // Check if already used
            if used {
                print("❌ Invitation token already used: \(tokenId)")
                return nil
            }
            
            // Check if expired
            if expiresAt.dateValue() < Date() {
                print("❌ Invitation token expired: \(tokenId)")
                return nil
            }
            
            // Check if user is trying to connect to themselves
            if grantedBy == usedBy {
                print("❌ User cannot connect to themselves: \(usedBy)")
                return nil
            }
            
            // Mark as used
            transaction.updateData([
                "used": true,
                "usedBy": usedBy,
                "usedAt": Timestamp(date: Date())
            ], forDocument: docRef)
            
            print("✅ Successfully consumed invitation token: \(tokenId) by user: \(usedBy)")
            return grantedBy
        }
        
        return result as? String
    }
    
    func cleanupExpiredInvitations() async throws {
        let now = Timestamp(date: Date())
        let snapshot = try await db.collection("pendingInvitations")
            .whereField("expiresAt", isLessThan: now)
            .getDocuments()
        
        let batch = db.batch()
        for document in snapshot.documents {
            batch.deleteDocument(document.reference)
        }
        
        try await batch.commit()
        print("🧹 Cleaned up \(snapshot.documents.count) expired invitation tokens")
    }
    
    func revokePendingInvitation(tokenId: String, grantedBy: String) async throws {
        let docRef = db.collection("pendingInvitations").document(tokenId)
        let document = try await docRef.getDocument()
        
        guard document.exists,
              let data = document.data(),
              let tokenGrantedBy = data["grantedBy"] as? String,
              tokenGrantedBy == grantedBy else {
            throw NSError(domain: "FirestoreService", code: 403, userInfo: [NSLocalizedDescriptionKey: "Not authorized to revoke this invitation"])
        }
        
        try await docRef.delete()
        print("🗑️ Revoked pending invitation token: \(tokenId)")
    }
    
    // MARK: - Messages
    
    func saveMessage(_ message: Message, for userId: String, tangleOwnerId: String) async throws {
        let messageData: [String: Any] = [
            "id": message.id?.uuidString ?? UUID().uuidString,
            "content": message.content ?? "",
            "isFromUser": message.isFromUser,
            "timestamp": Timestamp(date: message.timestamp ?? Date()),
            "userId": userId,
            "tangleOwnerId": tangleOwnerId
        ]
        
        // Messages are stored in a subcollection under the CONVERSATION PARTICIPANT (userId)
        // This way, each user's tangle conversations are stored in their own collection
        try await db.collection("users").document(userId)
            .collection("tangles")
            .document(tangleOwnerId)
            .collection("messages")
            .document(messageData["id"] as! String)
            .setData(messageData)
    }
    
    func fetchMessages(for userId: String, tangleOwnerId: String) async throws -> [FirestoreMessage] {
        let snapshot = try await db.collection("users").document(userId)
            .collection("tangles")
            .document(tangleOwnerId)
            .collection("messages")
            .order(by: "timestamp", descending: false)
            .getDocuments()
        
        return snapshot.documents.compactMap { document in
            try? document.data(as: FirestoreMessage.self)
        }
    }
    
    func deleteMessage(messageId: String, for userId: String, tangleOwnerId: String) async throws {
        try await db.collection("users").document(userId)
            .collection("tangles")
            .document(tangleOwnerId)
            .collection("messages")
            .document(messageId)
            .delete()
    }
    
    // MARK: - Personal Notes
    
    func savePersonalNote(for tangleOwnerUID: String, note: String) async throws {
        guard let currentUserUID = Auth.auth().currentUser?.uid else { 
            throw NSError(domain: "FirestoreError", code: 401, userInfo: [NSLocalizedDescriptionKey: "No authenticated user"])
        }
        
        // Store personal note as a field in the tangle document
        let noteData: [String: Any] = [
            "personalNote": note,
            "personalNoteLastUpdated": FieldValue.serverTimestamp()
        ]
        
        try await db.collection("users")
            .document(currentUserUID)
            .collection("tangles")
            .document(tangleOwnerUID)
            .setData(noteData, merge: true)
        
        print("✅ Saved personal note for tangle owner: \(tangleOwnerUID)")
    }
    
    func loadPersonalNote(for tangleOwnerUID: String) async throws -> String? {
        guard let currentUserUID = Auth.auth().currentUser?.uid else { 
            return nil
        }
        
        let doc = try await db.collection("users")
            .document(currentUserUID)
            .collection("tangles")
            .document(tangleOwnerUID)
            .getDocument()
            
        let note = doc.data()?["personalNote"] as? String
        print("📝 Loaded personal note for tangle owner \(tangleOwnerUID): \(note != nil ? "found" : "not found")")
        return note
    }
    
    func deletePersonalNote(for tangleOwnerUID: String) async throws {
        guard let currentUserUID = Auth.auth().currentUser?.uid else { return }
        
        // Remove the personal note fields from the tangle document
        let updates: [String: Any] = [
            "personalNote": FieldValue.delete(),
            "personalNoteLastUpdated": FieldValue.delete()
        ]
        
        try await db.collection("users")
            .document(currentUserUID)
            .collection("tangles")
            .document(tangleOwnerUID)
            .updateData(updates)
        
        print("🗑️ Deleted personal note for tangle owner: \(tangleOwnerUID)")
    }
    
    // MARK: - Real-time Listeners
    
    func listenToJournalEntries(for userId: String, completion: @escaping ([FirestoreJournalEntry]) -> Void) -> ListenerRegistration {
        return db.collection("users").document(userId)
            .collection("journalEntries")
            .order(by: "createdAt", descending: true)
            .addSnapshotListener { snapshot, error in
                guard let documents = snapshot?.documents else {
                    print("Error fetching journal entries: \(error?.localizedDescription ?? "Unknown error")")
                    return
                }
                
                let entries = documents.compactMap { document in
                    try? document.data(as: FirestoreJournalEntry.self)
                }
                
                completion(entries)
            }
    }
    
    func listenToMessages(for userId: String, tangleOwnerId: String, completion: @escaping ([FirestoreMessage]) -> Void) -> ListenerRegistration {
        return db.collection("users").document(userId)
            .collection("tangles")
            .document(tangleOwnerId)
            .collection("messages")
            .order(by: "timestamp", descending: false)
            .addSnapshotListener { snapshot, error in
                guard let documents = snapshot?.documents else {
                    print("Error fetching messages: \(error?.localizedDescription ?? "Unknown error")")
                    return
                }
                
                let messages = documents.compactMap { document in
                    try? document.data(as: FirestoreMessage.self)
                }
                
                completion(messages)
            }
    }
    
    // MARK: - Sync Operations
    
    // Sync journal entries from Firestore to Core Data for new device login
    func syncJournalEntriesToLocal(for userId: String, context: NSManagedObjectContext) async throws {
        print("🔄 Syncing journal entries from Firestore to Core Data for user: \(userId)")
        
        // Fetch all journal entries from Firestore
        let firestoreEntries = try await fetchJournalEntries(for: userId)
        print("📊 Found \(firestoreEntries.count) journal entries in Firestore")
        
        // Create Core Data entities from Firestore data
        for firestoreEntry in firestoreEntries {
            await createOrUpdateLocalJournalEntry(firestoreEntry, context: context)
        }
        
        await MainActor.run {
            do {
                try context.save()
                print("✅ Successfully synced \(firestoreEntries.count) journal entries from Firestore to Core Data")
            } catch {
                print("❌ Error saving journal entries to Core Data: \(error)")
            }
        }
    }
    
    // Helper to create local Core Data journal entry from Firestore data
    private func createOrUpdateLocalJournalEntry(_ firestoreEntry: FirestoreJournalEntry, context: NSManagedObjectContext) async {
        await context.perform {
            // Check if this entry already exists in Core Data
            let existingEntryRequest: NSFetchRequest<JournalEntry> = JournalEntry.fetchRequest()
            if let entryUUID = UUID(uuidString: firestoreEntry.id) {
                existingEntryRequest.predicate = NSPredicate(format: "id == %@", entryUUID as CVarArg)
            } else {
                existingEntryRequest.predicate = NSPredicate(value: false) // Invalid UUID, no matches
            }
            existingEntryRequest.fetchLimit = 1
            
            do {
                let existingEntries = try context.fetch(existingEntryRequest)
                if !existingEntries.isEmpty {
                    print("✅ Journal entry already exists in Core Data: \(firestoreEntry.id)")
                    return
                }
            } catch {
                print("❌ Error checking for existing journal entry: \(error)")
            }
            
            // Find the user for this entry
            let userRequest: NSFetchRequest<User> = User.fetchRequest()
            userRequest.predicate = NSPredicate(format: "appleID == %@", firestoreEntry.userId)
            userRequest.fetchLimit = 1
            
            do {
                let users = try context.fetch(userRequest)
                guard let user = users.first else {
                    print("⚠️ User not found for journal entry: \(firestoreEntry.userId)")
                    return
                }
                
                // Create the journal entry
                let entry = JournalEntry(context: context)
                entry.id = UUID(uuidString: firestoreEntry.id) ?? UUID()
                entry.content = firestoreEntry.content
                entry.title = firestoreEntry.title
                entry.createdAt = firestoreEntry.createdAt
                entry.updatedAt = firestoreEntry.updatedAt ?? firestoreEntry.createdAt
                entry.user = user
                
                // Try to match the prompt if available
                if let promptText = firestoreEntry.promptText {
                    let promptRequest: NSFetchRequest<JournalPrompt> = JournalPrompt.fetchRequest()
                    promptRequest.predicate = NSPredicate(format: "text == %@", promptText)
                    promptRequest.fetchLimit = 1
                    
                    do {
                        let prompts = try context.fetch(promptRequest)
                        entry.prompt = prompts.first
                    } catch {
                        print("❌ Error finding prompt for entry: \(error)")
                    }
                }
                
                print("✅ Created local journal entry: \(firestoreEntry.title ?? "Untitled")")
                
            } catch {
                print("❌ Error creating journal entry: \(error)")
            }
        }
    }
    
    // Sync permissions from Firestore to Core Data - Firestore is single source of truth
    func syncPermissionsToLocal(for userId: String, context: NSManagedObjectContext) async throws {
        print("🔄 Syncing permissions from Firestore for user: \(userId)")
        print("🧹 CLEARING all existing permissions from Core Data first...")
        
        await MainActor.run {
            // STEP 1: Clear ALL existing permissions from Core Data
            let fetchRequest: NSFetchRequest<TanglePermission> = TanglePermission.fetchRequest()
            
            do {
                let existingPermissions = try context.fetch(fetchRequest)
                print("🗑️ Found \(existingPermissions.count) existing permissions to delete")
                
                for permission in existingPermissions {
                    context.delete(permission)
                }
                
                try context.save()
                print("✅ Cleared all existing permissions from Core Data")
            } catch {
                print("❌ Error clearing existing permissions: \(error)")
            }
        }
        
        // STEP 2: Fetch fresh permissions from Firestore (including inactive ones)
        let firestorePermissions = try await fetchAllTanglePermissions(for: userId)
        print("📊 Found \(firestorePermissions.count) permissions in Firestore (active and inactive)")
        
        // STEP 3: Create fresh Core Data entities from Firestore data
        for firestorePermission in firestorePermissions {
            await createOrUpdateLocalPermission(firestorePermission, context: context)
        }
        
        await MainActor.run {
            do {
                try context.save()
                print("✅ Successfully synced \(firestorePermissions.count) permissions from Firestore to Core Data")
            } catch {
                print("❌ Error saving permissions to Core Data: \(error)")
            }
        }
    }
    
    // Helper to create local Core Data permission from Firestore data
    private func createOrUpdateLocalPermission(_ firestorePermission: FirestoreTanglePermission, context: NSManagedObjectContext) async {
        // Get the current authenticated user's Firebase UID 
        let currentFirebaseUID = Auth.auth().currentUser?.uid
        
        // Only create Core Data entities for permissions where the current user is involved
        guard firestorePermission.grantedBy == currentFirebaseUID || firestorePermission.grantedTo == currentFirebaseUID else {
            print("⏭️ Skipping permission - current user not involved: \(firestorePermission.grantedBy) → \(firestorePermission.grantedTo)")
            return
        }
        
        // Perform Core Data operations on the context's queue to ensure thread safety
        await context.perform {
            // Check if this permission already exists in Core Data using the Firestore ID
            let existingPermissionRequest: NSFetchRequest<TanglePermission> = TanglePermission.fetchRequest()
            if let permissionUUID = UUID(uuidString: firestorePermission.id) {
                existingPermissionRequest.predicate = NSPredicate(format: "id == %@", permissionUUID as CVarArg)
            } else {
                existingPermissionRequest.predicate = NSPredicate(value: false) // Invalid UUID, no matches
            }
            existingPermissionRequest.fetchLimit = 1
            
            do {
                let existingPermissions = try context.fetch(existingPermissionRequest)
                if !existingPermissions.isEmpty {
                    print("✅ Permission already exists in Core Data with Firestore ID: \(firestorePermission.id)")
                    return
                }
            } catch {
                print("❌ Error checking for existing permission: \(error)")
            }
            
            // Find or create users based on Firebase UIDs - now async
            Task {
                let grantedByUser = await self.findOrCreateUser(firebaseUID: firestorePermission.grantedBy, context: context)
                let grantedToUser = await self.findOrCreateUser(firebaseUID: firestorePermission.grantedTo, context: context)
        
                // Ensure we have valid users before creating permission
                guard grantedByUser != nil || grantedToUser != nil else {
                    print("❌ Cannot create permission - both users are nil")
                    return
                }
                
                await context.perform {
                    // Create the permission using the Firestore ID
        let permission = TanglePermission(context: context)
        permission.id = UUID(uuidString: firestorePermission.id) ?? UUID()
        permission.createdAt = firestorePermission.createdAt
                    permission.isActive = firestorePermission.isActive  // Store the active status
                    
                    // Safely assign users (Core Data can handle nil for optional relationships)
        permission.grantedBy = grantedByUser
        permission.grantedTo = grantedToUser
        
        // Link to the grantor's tangle
        if let grantor = grantedByUser, let tangle = grantor.tangle {
            permission.tangle = tangle
        }
        
                    let status = firestorePermission.isActive ? "ACTIVE" : "INACTIVE"
                    print("✅ Created local permission (\(status)): \(grantedByUser?.name ?? "Unknown") → \(grantedToUser?.name ?? "Unknown")")
                }
            }
        }
    }
    
    // Helper to find or create user by Firebase UID - now async to prevent deadlocks
    private func findOrCreateUser(firebaseUID: String, context: NSManagedObjectContext) async -> User? {
        print("🔍 Finding or creating user for Firebase UID: \(firebaseUID)")
        
        // Get the current authenticated user's Firebase UID for comparison
        let currentFirebaseUID = Auth.auth().currentUser?.uid
        
        // Perform Core Data fetch operations on the context's queue
        let existingUser = await context.perform { () -> User? in
        do {
            // First, try to find a user with this Firebase UID stored in appleID field
            let firebaseUserRequest: NSFetchRequest<User> = User.fetchRequest()
            firebaseUserRequest.predicate = NSPredicate(format: "appleID == %@", firebaseUID)
            firebaseUserRequest.fetchLimit = 1
            
            let existingFirebaseUsers = try context.fetch(firebaseUserRequest)
            if let existingUser = existingFirebaseUsers.first {
                print("✅ Found existing user with Firebase UID: \(existingUser.name ?? "Unknown")")
                return existingUser
            }
            
            // Check if this Firebase UID matches the current authenticated user
            if firebaseUID == currentFirebaseUID {
                // This is the current authenticated user - find their existing Core Data user
                // Look for a user with an active tangle and conversation (indicates main user)
                let currentUserRequest: NSFetchRequest<User> = User.fetchRequest()
                currentUserRequest.predicate = NSPredicate(format: "ANY tangle.conversations.isWithOwnTangle == YES")
                currentUserRequest.fetchLimit = 1
                
                let currentUsers = try context.fetch(currentUserRequest)
                if let currentUser = currentUsers.first {
                    // Store the Firebase UID in the existing user
                    currentUser.appleID = firebaseUID
                    print("✅ Found existing Core Data user and linked Firebase UID: \(currentUser.name ?? "Unknown")")
                    return currentUser
                }
                
                // Fallback: if no user with own tangle, use the first active user
                let allUsers = try context.fetch(User.fetchRequest())
                if let firstUser = allUsers.first(where: { $0.status == "active" }) {
                    // Store the Firebase UID in the existing user
                    firstUser.appleID = firebaseUID
                    print("✅ Using first active user as current user and linked Firebase UID: \(firstUser.name ?? "Unknown")")
                    return firstUser
                }
            }
            
                return nil
            } catch {
                print("❌ Error finding existing user: \(error)")
                return nil
            }
        }
        
        // If we found an existing user, return it
        if let user = existingUser {
            return user
        }
        
        // For other Firebase UIDs, fetch real name from Firestore - now properly async
            print("🔍 Fetching real user data from Firestore for UID: \(firebaseUID)")
            
                do {
                    let userDoc = try await db.collection("users").document(firebaseUID).getDocument()
            let firestoreUserName: String?
            
                    if userDoc.exists, let userData = userDoc.data(), let name = userData["name"] as? String {
                        firestoreUserName = name
                        print("✅ Found real name in Firestore: '\(name)' for UID: \(firebaseUID)")
                    } else {
                        print("⚠️ No user data found in Firestore for UID: \(firebaseUID)")
                firestoreUserName = nil
            }
            
            // Only create user if we found real data in Firestore
            guard let realName = firestoreUserName else {
                print("❌ Cannot create user - no real data found in Firestore for UID: \(firebaseUID)")
                return nil
            }
            
            // Create user with real name from Firestore - on the context's queue
            return await context.perform { () -> User in
            // Create user with real name from Firestore
            let user = NSEntityDescription.insertNewObject(forEntityName: "User", into: context) as! User
            user.id = UUID()
            user.appleID = firebaseUID  // Store Firebase UID in appleID field
            user.name = realName  // Use real name from Firestore
            user.createdAt = Date()
            user.status = "active"
            
            // Create a tangle for the user
            let tangle = NSEntityDescription.insertNewObject(forEntityName: "Tangle", into: context) as! Tangle
            tangle.id = UUID()
            tangle.lastUpdated = Date()
            tangle.user = user
            user.tangle = tangle
            
            print("✅ Created real user '\(realName)' for Firebase UID: \(firebaseUID)")
            return user
            }
            
        } catch {
            print("❌ Error fetching user from Firestore: \(error)")
            return nil
        }
    }
    
    // MARK: - Sync Operations for Admin Deletions
    
    // Sync journal entries from Firestore to detect deletions
    func syncJournalEntries(for userId: String, with coreDataEntries: [UUID]) async throws {
        let firestoreEntries = try await fetchJournalEntries(for: userId)
        let firestoreIds = Set(firestoreEntries.compactMap { UUID(uuidString: $0.id) })
        let coreDataIds = Set(coreDataEntries)
        
        // Find entries that exist in CoreData but not in Firestore (these were deleted by admin)
        let deletedFromFirestore = coreDataIds.subtracting(firestoreIds)
        
        if !deletedFromFirestore.isEmpty {
            print("Found \(deletedFromFirestore.count) journal entries deleted from Firestore by admin")
            // Post notification with the IDs that need to be deleted from CoreData
            NotificationCenter.default.post(
                name: NSNotification.Name("FirestoreJournalEntriesDeleted"),
                object: Array(deletedFromFirestore)
            )
        }
    }
    
    // Sync tangle permissions from Firestore to detect deletions
    func syncTanglePermissions(for userId: String, with coreDataPermissions: [String]) async throws {
        let firestorePermissions = try await fetchTanglePermissions(for: userId)
        let firestoreIds = Set(firestorePermissions.map { $0.id })
        let coreDataIds = Set(coreDataPermissions)
        
        // Find permissions that exist in CoreData but not in Firestore (these were deleted by admin)
        let deletedFromFirestore = coreDataIds.subtracting(firestoreIds)
        
        if !deletedFromFirestore.isEmpty {
            print("Found \(deletedFromFirestore.count) tangle permissions deleted from Firestore by admin")
            // Post notification with the IDs that need to be deleted from CoreData
            NotificationCenter.default.post(
                name: NSNotification.Name("FirestoreTanglePermissionsDeleted"),
                object: Array(deletedFromFirestore)
            )
        }
    }
    
    // Sync messages from Firestore to detect deletions
    func syncMessages(for userId: String, tangleOwnerId: String, with coreDataMessages: [UUID]) async throws {
        print("DEBUG: syncMessages called with userId=\(userId), tangleOwnerId=\(tangleOwnerId)")
        print("DEBUG: CoreData message IDs: \(coreDataMessages)")
        
        let firestoreMessages = try await fetchMessages(for: userId, tangleOwnerId: tangleOwnerId)
        print("DEBUG: Found \(firestoreMessages.count) messages in Firestore")
        print("DEBUG: Firestore message IDs: \(firestoreMessages.map { $0.id })")
        
        let firestoreIds = Set(firestoreMessages.compactMap { UUID(uuidString: $0.id) })
        let coreDataIds = Set(coreDataMessages)
        
        print("DEBUG: Firestore UUIDs: \(firestoreIds)")
        print("DEBUG: CoreData UUIDs: \(coreDataIds)")
        
        // Find messages that exist in CoreData but not in Firestore (these were deleted by admin)
        let deletedFromFirestore = coreDataIds.subtracting(firestoreIds)
        
        print("DEBUG: Messages to delete (in CoreData but not Firestore): \(deletedFromFirestore)")
        
        if !deletedFromFirestore.isEmpty {
            print("Found \(deletedFromFirestore.count) messages deleted from Firestore by admin")
            // Post notification with the IDs that need to be deleted from CoreData
            NotificationCenter.default.post(
                name: NSNotification.Name("FirestoreMessagesDeleted"),
                object: [
                    "messageIds": Array(deletedFromFirestore),
                    "userId": userId,
                    "tangleOwnerId": tangleOwnerId
                ]
            )
        }
    }
    
    // MARK: - Journal Prompts
    
    func fetchJournalPrompts() async throws -> [FirestoreJournalPrompt] {
        let snapshot = try await db.collection("prompts")
            .whereField("isActive", isEqualTo: true)
            .order(by: "sortOrder", descending: false)
            .getDocuments()
        
        return snapshot.documents.compactMap { document in
            try? document.data(as: FirestoreJournalPrompt.self)
        }
    }
    
    func syncJournalPromptsToLocal(context: NSManagedObjectContext) async throws {
        let firestorePrompts = try await fetchJournalPrompts()
        
        // Clear existing prompts and mapping
        let fetchRequest: NSFetchRequest<JournalPrompt> = JournalPrompt.fetchRequest()
        let existingPrompts = try context.fetch(fetchRequest)
        
        for prompt in existingPrompts {
            context.delete(prompt)
        }
        promptIdMapping.removeAll()
        
        // Add new prompts from Firestore
        for (index, firestorePrompt) in firestorePrompts.enumerated() {
            let localPrompt = JournalPrompt(context: context)
            let coreDataId = UUID()
            localPrompt.id = coreDataId
            localPrompt.text = firestorePrompt.text
            localPrompt.category = firestorePrompt.category
            localPrompt.sortOrder = Int16(index)
            localPrompt.isActive = firestorePrompt.isActive
            localPrompt.createdAt = firestorePrompt.createdAt
            
            // Store the mapping from CoreData UUID to Firestore ID
            promptIdMapping[coreDataId] = firestorePrompt.id
        }
        
        try context.save()
        print("Synced \(firestorePrompts.count) prompts from Firestore")
        print("Prompt ID mappings: \(promptIdMapping)")
    }
    
    // Sync insights from Firestore to local UserDefaults for new device login
    func syncInsightsToLocal(for userId: String) async throws {
        print("🔄 Syncing insights from Firestore to UserDefaults for user: \(userId)")
        
        // Fetch user document from Firestore
        let userRef = db.collection("users").document(userId)
        let userDoc = try await userRef.getDocument()
        
        guard let userData = userDoc.data(),
              let insights = userData["insights"] as? [String: Any] else {
            print("📊 No insights found in Firestore for user: \(userId)")
            return
        }
        
        // Get user-specific keys for UserDefaults
        let reflectionsKey = "tangle_reflections_\(userId)"
        let themesKey = "tangle_themes_\(userId)"
        let countKey = "tangle_last_entry_count_\(userId)"
        let timestampKey = "tangle_last_generation_time_\(userId)"
        
        // Extract reflections
        if let reflectionsData = insights["reflections"] as? [[String: Any]] {
            let reflections = reflectionsData.compactMap { reflectionDict -> Reflection? in
                guard let content = reflectionDict["content"] as? String else { return nil }
                
                let date: Date
                if let timestamp = reflectionDict["date"] as? Timestamp {
                    date = timestamp.dateValue()
                } else if let dateString = reflectionDict["date"] as? String {
                    let formatter = ISO8601DateFormatter()
                    date = formatter.date(from: dateString) ?? Date()
                } else {
                    date = Date()
                }
                
                return Reflection(content: content, date: date)
            }
            
            // Save reflections to UserDefaults
            do {
                let reflectionsData = try JSONEncoder().encode(reflections)
                UserDefaults.standard.set(reflectionsData, forKey: reflectionsKey)
                print("✅ Synced \(reflections.count) reflections to UserDefaults")
            } catch {
                print("❌ Error encoding reflections: \(error)")
            }
        }
        
        // Extract themes
        if let themesData = insights["themes"] as? [[String: Any]] {
            let themes = themesData.compactMap { themeDict -> Theme? in
                guard let title = themeDict["title"] as? String,
                      let description = themeDict["description"] as? String else { return nil }
                
                return Theme(title: title, description: description)
            }
            
            // Save themes to UserDefaults
            do {
                let themesData = try JSONEncoder().encode(themes)
                UserDefaults.standard.set(themesData, forKey: themesKey)
                print("✅ Synced \(themes.count) themes to UserDefaults")
            } catch {
                print("❌ Error encoding themes: \(error)")
            }
        }
        
        // Extract metadata if available
        if let lastUpdated = insights["lastUpdated"] as? Timestamp {
            UserDefaults.standard.set(lastUpdated.dateValue(), forKey: timestampKey)
        }
        
        print("✅ Successfully synced insights from Firestore to UserDefaults")
    }
    
    // Helper structs for insights sync (these should match the ones in ContentView)
    private struct Reflection: Codable {
        var id = UUID()
        let content: String
        let date: Date
    }
    
    private struct Theme: Codable {
        var id = UUID()
        let title: String
        let description: String
    }
}

// MARK: - Firestore Models

struct FirestoreJournalEntry: Codable {
    let id: String
    let content: String
    let createdAt: Date
    let userId: String
    let title: String?
    let updatedAt: Date?
    let promptId: String?
    let promptText: String? // Add prompt text for fallback matching
}

struct FirestoreTanglePermission: Codable {
    let id: String
    let grantedBy: String
    let grantedTo: String
    let createdAt: Date
    let isActive: Bool
}

struct FirestoreMessage: Codable {
    let id: String
    let content: String
    let isFromUser: Bool
    let timestamp: Date
    let userId: String
    let tangleOwnerId: String
}

struct FirestoreJournalPrompt: Codable {
    let id: String
    let text: String
    let category: String
    let createdAt: Date
    let isActive: Bool
    let sortOrder: Int
} 