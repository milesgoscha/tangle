//
//  ContentView.swift
//  tangle
//
//  Created by Miles Goscha on 5/15/25.
//

import SwiftUI
import CoreData
import ImageIO // For GIF handling
import Contacts
import ContactsUI
import UserNotifications
import Foundation
import AuthenticationServices
import FirebaseAuth
import FirebaseFirestore

// Import CoreData entities
// Add this to make generated CoreData classes available
// These entities are auto-generated with class name pattern from the data model

// PreferenceKey for dynamic text height calculation
struct ViewHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

// Model for messages
struct MessageItem: Identifiable {
    let id = UUID()
    let senderName: String
    let messagePreview: String
    let timestamp: String
    let isActive: Bool
    
    init(senderName: String, messagePreview: String, timestamp: String, isActive: Bool = true) {
        self.senderName = senderName
        self.messagePreview = messagePreview
        self.timestamp = timestamp
        self.isActive = isActive
    }
}

// Model for chat messages in a conversation
struct ChatMessage: Identifiable {
    let id = UUID()
    let isFromUser: Bool
    let content: String
    let timestamp: Date
}

// Updated to use CoreData JournalEntry
struct JournalEntryCard: View {
    let entry: JournalEntry
    @Binding var expandedID: UUID?
    var onEdit: (JournalEntry) -> Void
    var onDelete: (JournalEntry) -> Void
    
    var isExpanded: Bool {
        expandedID == entry.id
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Title - only show if it exists (hide for free writing entries)
            if let title = entry.title, !title.isEmpty {
                Text(title)
                    .font(.headline)
                    .fontWeight(.bold)
            }
            
            // Content preview or full content
            Group {
                if isExpanded {
                    Text(entry.content ?? "")
                        .font(.subheadline)
                        .foregroundColor(.primary)
                        .multilineTextAlignment(.leading)
                } else {
                    Text(entry.content ?? "")
                        .font(.subheadline)
                        .foregroundColor(.primary)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                }
            }
            .id("content-\(isExpanded)") // Force view replacement
            .animation(.spring(response: 0.4, dampingFraction: 0.8), value: isExpanded)
            
            // Date and menu
            HStack {
                Text(entry.createdAt ?? Date(), style: .date)
                    .font(.caption)
                    .foregroundColor(.secondary)
                
                Spacer()
                
                Menu {
                    Button(action: {
                        onEdit(entry)
                    }) {
                        Label("Edit", systemImage: "pencil")
                    }
                    
                    Button(role: .destructive, action: {
                        onDelete(entry)
                    }) {
                        Label("Delete", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .foregroundColor(.secondary)
                        .padding(8)
                }
            }
        }
        .padding()
        .background(Color.white)
        .cornerRadius(12)
        .shadow(color: Color.black.opacity(0.1), radius: 4, x: 0, y: 2)
        .padding(.horizontal)
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: isExpanded)
        .onTapGesture {
            withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
                expandedID = isExpanded ? nil : entry.id
            }
        }
    }
}

// Individual chat view
struct ChatView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.managedObjectContext) private var viewContext
    let contact: MessageItem
    
    // Fetch messages for this conversation
    @FetchRequest private var messages: FetchedResults<Message>
    
    // State variables 
    @State private var newMessage: String = ""
    @FocusState private var isInputFocused: Bool
    @State private var showingTangleProfile: Bool = false
    @State private var isGeneratingResponse: Bool = false
    @State private var hasLoadedMessages: Bool = false // Add this to match MyTanglesChatView
    @State private var hasPermission: Bool = true // Track if user still has permission
    @State private var isCheckingPermission: Bool = false // Track permission check state
    
    // Create an instance of the API service for API access
    @StateObject private var apiService = APIService()
    
    // Add Firestore and Firebase Auth services for message syncing
    @StateObject private var firestoreService = FirestoreService()
    @StateObject private var firebaseAuth = FirebaseAuthService()
    
    // Current conversation with the contact
    private var conversation: TangleConversation? {
        // Get current user and extract the owning user name from the tangle name
        guard let currentUser = getCurrentUser() else {
            print("Error: No current user found")
            return nil
        }
        
        // Extract the user name from the tangle contact name (e.g., "Alice's Tangle" -> "Alice")
        let contactUserName = contact.senderName.replacingOccurrences(of: "'s Tangle", with: "")
        print("Looking for conversation with \(contactUserName)'s Tangle")
        
        do {
            // First, try to find the user who owns this tangle
            let userFetchRequest: NSFetchRequest<User> = User.fetchRequest()
            userFetchRequest.predicate = NSPredicate(format: "name == %@", contactUserName)
            let potentialOwners = try viewContext.fetch(userFetchRequest)
            
            // Prefer users with Firebase UID set (appleID field not nil/empty)
            let tangleOwner = potentialOwners.first { user in
                user.appleID != nil && !user.appleID!.isEmpty
            } ?? potentialOwners.first
            
            if let tangleOwner = tangleOwner, let ownerTangle = tangleOwner.tangle {
                print("Found tangle owner: \(tangleOwner.name ?? "unknown")")
                
                // Now find a conversation between current user and this specific tangle
                let fetchRequest: NSFetchRequest<TangleConversation> = TangleConversation.fetchRequest()
                fetchRequest.predicate = NSPredicate(format: "user == %@ AND tangle == %@ AND isWithOwnTangle == NO", 
                                                    currentUser, ownerTangle)
                
                let results = try viewContext.fetch(fetchRequest)
                if let conversation = results.first {
                    print("Found existing conversation between \(currentUser.name ?? "current user") and \(tangleOwner.name ?? "tangle owner")")
                    return conversation
                } else {
                    // Only create a new conversation if we have an active permission
                    // This prevents creating conversations for revoked permissions
                    if contact.isActive {
                    print("Creating new conversation between \(currentUser.name ?? "current user") and \(tangleOwner.name ?? "tangle owner")")
                    let conversation = TangleConversation(context: viewContext)
                    conversation.id = UUID()
                    conversation.isWithOwnTangle = false
                    conversation.lastUpdated = Date()
                    conversation.user = currentUser
                    conversation.tangle = ownerTangle
                    
                    try viewContext.save()
                    return conversation
                    } else {
                        print("No existing conversation found and permission inactive - not creating new conversation")
                        return nil
                    }
                }
            } else {
                print("Error: Could not find user with name \(contactUserName)")
            }
        } catch {
            print("Error getting or creating conversation: \(error)")
        }
        
        return nil
    }
    
    // Get the appropriate tangle image for the contact
    var tangleImage: String {
        // Extract user name from "User Name's Tangle" format
        let userName = contact.senderName.replacingOccurrences(of: "'s Tangle", with: "")
        return getTangleImageForUser(userName)
    }
    
    // Helper function to get a consistent tangle image for any user based on their name
    private func getTangleImageForUser(_ userName: String) -> String {
        // Return default tangle for empty names
        guard !userName.isEmpty else { return "tangle" }
        
        // Use hash of the user's name to consistently assign a tangle image
        let hash = abs(userName.hashValue)
        let tangleNumber = (hash % 7) + 1  // Will give us 1-7
        
        return "tangle_\(tangleNumber)"
    }
    
    init(contact: MessageItem) {
        self.contact = contact
        print("DEBUG: ChatView initialized for \(contact.senderName)")
        
        // Create a fetch request for messages belonging to this conversation
        let fetchRequest: NSFetchRequest<Message> = Message.fetchRequest()
        
        // Sort by timestamp
        fetchRequest.sortDescriptors = [NSSortDescriptor(keyPath: \Message.timestamp, ascending: true)]
        
        // We'll use an always-false predicate at first, then update it in onAppear
        // This prevents unnecessary fetches before we have the conversation object
        fetchRequest.predicate = NSPredicate(value: false)
        
        // Initialize the fetch request with caching enabled
        _messages = FetchRequest(fetchRequest: fetchRequest, animation: .default)
    }

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                // Custom header
                HStack {
                    // Avatar and name on left
                    HStack(spacing: 0) {
                        Image(tangleImage)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 30, height: 30)
                            .padding(.trailing, -3) // Compensate for PNG whitespace
                        
                        HStack(spacing: 4) {
                            Text(contact.senderName)
                                .font(.headline)
                            
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundColor(.gray)
                        }
                        .padding(.leading, 8) // Add some spacing back to maintain alignment
                        .contentShape(Rectangle())
                        .onTapGesture {
                            showingTangleProfile = true
                        }
                    }
                    
                    Spacer()
                    
                    // Done button on right
                    Button(action: { dismiss() }) {
                        Text("Done")
                            .fontWeight(.semibold)
                            .foregroundColor(.blue)
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 12)
                .background(Color(red: 0.98, green: 0.97, blue: 0.96))
                .shadow(color: Color.black.opacity(0.05), radius: 2, x: 0, y: 1)
                
                // Chat messages or empty state
                if (!hasLoadedMessages || messages.isEmpty) && hasPermission {
                    VStack(spacing: 20) {
                        Image(systemName: "bubble.left.and.bubble.right")
                            .font(.system(size: 48))
                            .foregroundColor(.gray)
                            .padding(.top, 60)
                        
                        Text("No conversations yet")
                            .font(.title2)
                            .fontWeight(.semibold)
                        
                        Text("This is your private space to reflect, ask questions, and get insights from your Tangle. Start a conversation to see how your writing shapes your Tangle's responses.")
                            .font(.body)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollViewReader { scrollProxy in
                    ScrollView {
                        LazyVStack(spacing: 12) {
                            ForEach(messages) { message in
                                MessageBubble(message: message)
                                        .id(message.id) // Add ID for scrolling
                            }
                                
                            if !hasPermission {
                                Text("You no longer have permission to chat with this Tangle")
                                    .font(.subheadline)
                                    .foregroundColor(.gray)
                                    .multilineTextAlignment(.center)
                                    .padding(.vertical, 8)
                                    .frame(maxWidth: .infinity)
                                    .background(Color(red: 0.98, green: 0.97, blue: 0.96))
                                    .cornerRadius(8)
                                    .padding(.horizontal)
                            }
                                
                                // Invisible anchor for scrolling
                                Color.clear
                                    .frame(height: 1)
                                    .id("bottom-anchor")
                        }
                        .padding(.horizontal)
                        .padding(.top, 8)
                            .padding(.bottom, 20) // Add bottom padding for scroll comfort
                    }
                    .background(Color(red: 0.98, green: 0.97, blue: 0.96))
                        .onChange(of: messages.count) { _, _ in
                            // Scroll to the bottom anchor when messages change
                            withAnimation {
                                scrollProxy.scrollTo("bottom-anchor", anchor: .bottom)
                            }
                        }
                        .onAppear {
                            // Scroll to bottom when view first appears
                            // Small delay to ensure content is rendered
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                                withAnimation {
                                    scrollProxy.scrollTo("bottom-anchor", anchor: .bottom)
                                }
                            }
                        }
                    }
                }
                
                // Message input area
                HStack(alignment: .bottom, spacing: 12) {
                    // Multi-line text input with proper sizing
                    if #available(iOS 16.0, *) {
                        TextField("Message...", text: $newMessage, axis: .vertical)
                            .lineLimit(1...5) // Grows from 1 to 5 lines
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                        .background(Color.gray.opacity(hasPermission ? 0.15 : 0.05))
                        .cornerRadius(20)
                        .focused($isInputFocused)
                        .disabled(!hasPermission)
                    } else {
                        // Fallback for iOS 15 and earlier
                        ZStack(alignment: .topLeading) {
                            // Invisible text to calculate height
                            Text(newMessage.isEmpty ? "Message..." : newMessage)
                                .font(.system(size: 17))
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                                .opacity(0)
                                .lineLimit(5)
                                .fixedSize(horizontal: false, vertical: true)
                                .background(GeometryReader { geometry in
                                    Color.clear.preference(key: ViewHeightKey.self, value: geometry.size.height)
                                })
                            
                            TextEditor(text: $newMessage)
                                .font(.system(size: 17))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .scrollContentBackground(.hidden)
                                .frame(minHeight: 36, maxHeight: 120)
                                .background(Color.gray.opacity(hasPermission ? 0.15 : 0.05))
                                .cornerRadius(20)
                                .focused($isInputFocused)
                                .disabled(!hasPermission)
                                .overlay(
                                    Group {
                                        if newMessage.isEmpty {
                                            Text("Message...")
                                                .font(.system(size: 17))
                                                .foregroundColor(.gray)
                                                .padding(.horizontal, 16)
                                                .padding(.vertical, 10)
                                                .allowsHitTesting(false)
                                        }
                                    },
                                    alignment: .topLeading
                                )
                        }
                    }
                    
                    if isGeneratingResponse {
                        // Show loading spinner when generating response
                        ProgressView()
                            .progressViewStyle(CircularProgressViewStyle())
                            .frame(width: 28, height: 28)
                            .padding(.trailing, 4)
                    } else {
                        // Show the send button when not loading
                    Button(action: sendMessage) {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 28))
                            .foregroundColor(hasPermission ? .blue : .gray)
                    }
                    .disabled(newMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !hasPermission)
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 12)
                .background(Color(red: 0.98, green: 0.97, blue: 0.96))
                .shadow(color: Color.black.opacity(0.05), radius: 5, x: 0, y: -2)
            }
        }
        .colorScheme(.light)
        .onAppear {
            print("DEBUG: ChatView onAppear triggered for \(contact.senderName)")
            
            // First reset state to ensure clean state
            hasLoadedMessages = false
            
            // Set initial permission state based on contact's isActive status
            hasPermission = contact.isActive
            
            // Check permission silently in background (this will update if needed)
            Task {
                await checkPermissionStatus()
            }
            
            // Update the fetch request to get messages for this conversation
            if let conversation = self.conversation {
                // Use a direct comparison predicate to ensure we get the right messages
                let predicate = NSPredicate(format: "conversation == %@", conversation)
                messages.nsPredicate = predicate
                
                print("Fetching messages for conversation: \(conversation.id?.uuidString ?? "nil"), found \(messages.count) messages")
                
                // Create welcome message if this is a new conversation with no messages
                if messages.isEmpty {
                    createWelcomeMessage()
                }
                
                // Force view refresh after a short delay
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                    self.hasLoadedMessages = true
                    print("Updated hasLoadedMessages to true, message count: \(messages.count)")
                }
            } else {
                print("ERROR: No conversation found for \(contact.senderName)")
            }
        }
        .sheet(isPresented: $showingTangleProfile) {
            TangleProfileView(isOwnTangle: false, tangleName: contact.senderName.replacingOccurrences(of: "'s Tangle", with: ""), showEmptyStates: true)
        }
        .onChange(of: messages.count) { _, _ in
            print("ChatView: Messages count changed to: \(messages.count)")
            if messages.count > 0 {
                hasLoadedMessages = true
            } else if hasLoadedMessages {
                // If we previously had messages loaded but now have zero, 
                // this might indicate the predicate got broken by a Core Data refresh
                print("⚠️ ChatView: Message count dropped to zero unexpectedly - checking predicate")
                if let conversation = self.conversation {
                    let predicate = NSPredicate(format: "conversation == %@", conversation)
                    messages.nsPredicate = predicate
                    print("🔄 ChatView: Refreshed message predicate due to unexpected zero count")
                }
            }
        }
        .onDisappear {
            // Reset state when view disappears
            hasLoadedMessages = false
        }
    }
    
    func sendMessage() {
        guard !newMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard hasPermission else { 
            print("Cannot send message - permission revoked")
            return 
        }
        
        if let conversation = self.conversation {
            // Create user message
            createMessage(content: newMessage, isFromUser: true, in: conversation)
            
            // Clear input field and save the text
            let messageText = newMessage
            newMessage = ""
        
            // Set loading state
            isGeneratingResponse = true
            
            // Get the tangle owner (the person whose tangle is being shared)
            Task {
                // Extract the user name from tangle name (e.g., "Bob's Tangle" -> "Bob")
                let contactUserName = contact.senderName.replacingOccurrences(of: "'s Tangle", with: "")
                
                // Find the user who owns this tangle
                let userFetchRequest: NSFetchRequest<User> = User.fetchRequest()
                userFetchRequest.predicate = NSPredicate(format: "name == %@", contactUserName)
                
                do {
                    let potentialOwners = try viewContext.fetch(userFetchRequest)
                    print("DEBUG: Found \(potentialOwners.count) users with name '\(contactUserName)'")
                    
                    // Prefer users with Firebase UID set (appleID field not nil/empty)
                    let tangleOwner = potentialOwners.first { user in
                        user.appleID != nil && !user.appleID!.isEmpty
                    } ?? potentialOwners.first
                    
                    if let tangleOwner = tangleOwner {
                        print("Generating response from \(tangleOwner.name ?? "Unknown")'s Tangle")
                        print("DEBUG: TangleOwner found - Name: \(tangleOwner.name ?? "nil"), CoreData ID: \(tangleOwner.id?.uuidString ?? "nil"), Firebase UID: \(tangleOwner.appleID ?? "nil")")
                        
                        // Validate Firebase UID before proceeding
                        guard let tangleOwnerFirebaseUID = tangleOwner.appleID, 
                              !tangleOwnerFirebaseUID.isEmpty else {
                            print("❌ No Firebase UID found for tangle owner: \(tangleOwner.name ?? "Unknown")")
                            await MainActor.run {
                                let errorResponse = "I'm having trouble connecting with \(contactUserName)'s Tangle right now. Please try again later."
                                createMessage(content: errorResponse, isFromUser: false, in: conversation)
                                isGeneratingResponse = false
                            }
                            return
                        }
                        
                        // Get the tangle owner's journal entries for context
                        let entriesFetchRequest: NSFetchRequest<JournalEntry> = JournalEntry.fetchRequest()
                        entriesFetchRequest.predicate = NSPredicate(format: "user == %@", tangleOwner)
                        let _ = try viewContext.fetch(entriesFetchRequest)
                        
                        // Get the current user's journal entries for communication adaptation
                        let currentUser = getCurrentUser()
                        let currentUserEntriesFetchRequest: NSFetchRequest<JournalEntry> = JournalEntry.fetchRequest()
                        
                        // Safely construct predicate with proper type casting
                        if let currentUser = currentUser {
                            currentUserEntriesFetchRequest.predicate = NSPredicate(format: "user == %@", currentUser)
                        } else {
                            // If no current user, create a predicate that matches nothing
                            currentUserEntriesFetchRequest.predicate = NSPredicate(value: false)
                        }
                        
                        let _ = try viewContext.fetch(currentUserEntriesFetchRequest)
                        
                        // Let the API handle the sophisticated prompts instead of sending custom systemPrompt
                        // This ensures we use the API's privacy-aware and communication-adaptive prompts
                        
                        // Prepare messages for API
                        let messages = [
                            ["role": "user", "content": messageText]
                        ]
                        
                        // Call API Service with validated Firebase UID
                        let result = try await apiService.chat(
                            messages: messages,
                            tangleOwnerId: tangleOwnerFirebaseUID
                            // Removed systemPrompt to let API use its sophisticated prompts
                        )
                        
                        // Update UI on main thread with the response
                        await MainActor.run {
                            createMessage(content: result.message, isFromUser: false, in: conversation)
                            isGeneratingResponse = false
                        }
                    } else {
                        // Fallback if we can't find the tangle owner
                        await MainActor.run {
                            let fallbackResponse = "I'm having trouble connecting with \(contactUserName)'s thoughts right now."
                            createMessage(content: fallbackResponse, isFromUser: false, in: conversation)
                            isGeneratingResponse = false
                        }
                    }
                } catch {
                    print("Error generating shared tangle response: \(error)")
                    
                    // Fallback to default response on error
                    await MainActor.run {
                        let fallbackResponse = getAutoResponse(to: messageText)
                        createMessage(content: fallbackResponse, isFromUser: false, in: conversation)
                        isGeneratingResponse = false
                    }
                }
            }
        }
    }
    
    // Create welcome message for new conversations
    private func createWelcomeMessage() {
        if let conversation = self.conversation {
            let welcomeMessage = "Hello! I'm \(contact.senderName). How can I help you today?"
            createMessage(content: welcomeMessage, isFromUser: false, in: conversation)
        }
    }
    
    func getAutoResponse(to userMessage: String) -> String {
        // In a real app, this would connect to an AI service
        // For now we'll use some simple responses based on the contact name
        let responses = [
            "That's an interesting perspective.",
            "I see what you mean.",
            "Let me think about that.",
            "I hadn't considered that before.",
            "Tell me more about your thoughts on this."
        ]
        return responses.randomElement() ?? responses[0]
    }
    
    // Helper function to get the current user
    private func getCurrentUser() -> User? {
        let fetchRequest: NSFetchRequest<User> = User.fetchRequest()
        fetchRequest.predicate = NSPredicate(format: "ANY tangle.conversations.isWithOwnTangle == YES")
        fetchRequest.fetchLimit = 1
        do {
            let users = try viewContext.fetch(fetchRequest)
            return users.first
        } catch {
            print("Error fetching current user: \(error)")
            return nil
        }
    }
    
    // Create a new message in CoreData (ChatView version)
    private func createMessage(content: String, isFromUser: Bool, in conversation: TangleConversation) {
        let message = Message(context: viewContext)
        message.id = UUID()
        message.content = content
        message.isFromUser = isFromUser
        message.timestamp = Date()
        message.conversation = conversation
        
        // Update conversation lastUpdated time
        conversation.lastUpdated = Date()
        
        // Save to CoreData
        do {
            try viewContext.save()
            print("Message saved successfully: \(message.id?.uuidString ?? "nil") in conversation: \(conversation.id?.uuidString ?? "nil")")
            
            // Force refresh the @FetchRequest by re-setting the predicate
            DispatchQueue.main.async {
                let predicate = NSPredicate(format: "conversation == %@", conversation)
                self.messages.nsPredicate = predicate
                print("🔄 Manually refreshed ChatView messages fetch request, now showing \(self.messages.count) messages")
            }
            
            // Also save to Firestore
            Task {
                do {
                    guard let userId = firebaseAuth.currentUserUID else {
                        print("No authenticated user for Firestore save")
                        return
                    }
                    
                    let tangleOwnerId: String
                    if conversation.isWithOwnTangle {
                        tangleOwnerId = userId
                    } else {
                        // For shared tangles, use the Firebase UID from the appleID field
                        guard let ownerFirebaseUID = conversation.tangle?.user?.appleID else {
                            print("Cannot determine tangle owner Firebase UID for Firestore save")
                            return
                        }
                        tangleOwnerId = ownerFirebaseUID
                    }
                    
                    try await firestoreService.saveMessage(message, for: userId, tangleOwnerId: tangleOwnerId)
                    print("Message also saved to Firestore: \(message.id?.uuidString ?? "nil")")
                } catch {
                    print("Error saving message to Firestore: \(error)")
                }
            }
        } catch {
            print("Error creating message: \(error)")
        }
    }
    
    // Check permission status when opening chat
    private func checkPermissionStatus() async {
        guard let conversation = self.conversation else {
            print("No conversation found for permission check")
            return
        }
        
        // Get the tangle owner's Firebase UID
        guard let tangleOwnerFirebaseUID = conversation.tangle?.user?.appleID else {
            print("Cannot determine tangle owner Firebase UID for permission check")
            return
        }
        
        // Get the current user's Firebase UID
        guard let currentUserFirebaseUID = firebaseAuth.currentUserUID else {
            print("No authenticated user for permission check")
            return
        }
        
        // Check if the permission still exists in Firestore
        do {
            let permissionExists = try await firestoreService.checkPermissionExists(
                currentUserFirebaseUID: currentUserFirebaseUID,
                tangleOwnerFirebaseUID: tangleOwnerFirebaseUID
            )
            
            // Update UI on main thread
            await MainActor.run {
                let wasPermissionRevoked = hasPermission && !permissionExists // Detect revocation
                hasPermission = permissionExists
                
                if wasPermissionRevoked {
                    print("🚨 PERMISSION REVOKED: Will update Core Data and notify MessagesView after delay")
                    
                    // Delay both the Core Data update and notification to ensure ChatView stability
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                        // Update the Core Data permission to mark it as inactive
                        if let conversation = self.conversation,
                           let currentUser = conversation.user,
                           let tangleOwner = conversation.tangle?.user {
                            
                            let fetchRequest: NSFetchRequest<TanglePermission> = TanglePermission.fetchRequest()
                            fetchRequest.predicate = NSPredicate(format: "grantedBy == %@ AND grantedTo == %@", tangleOwner, currentUser)
                            
                            do {
                                let permissions = try viewContext.fetch(fetchRequest)
                                for permission in permissions {
                                    permission.isActive = false
                                    print("🔄 Marked Core Data permission as inactive")
                                }
                                try viewContext.save()
                            } catch {
                                print("❌ Error updating Core Data permission: \(error)")
                            }
                        }
                        
                        print("🚨 PERMISSION REVOKED: Notifying MessagesView to update shared tangle status")
                        // Post notification so MessagesView can update the shared tangle status in Tangles view
                        NotificationCenter.default.post(
                            name: NSNotification.Name("TanglePermissionRevoked"),
                            object: nil
                        )
                    }
                }
                
                print("Permission check result: \(permissionExists ? "Has permission" : "Permission revoked")")
            }
        } catch {
            print("Error checking permission status: \(error)")
        }
    }
}

// Message bubble component
struct MessageBubble: View {
    let message: Message
    @Environment(\.managedObjectContext) private var viewContext
    @StateObject private var firestoreService = FirestoreService()
    @StateObject private var firebaseAuth = FirebaseAuthService()
    
    var body: some View {
        HStack {
            if message.isFromUser {
                Spacer()
            }
            
            Text(message.content ?? "")
                .padding(12)
                .background(message.isFromUser ? Color.blue : Color.gray.opacity(0.2))
                .foregroundColor(message.isFromUser ? .white : .black)
                .cornerRadius(16)
                .padding(.leading, message.isFromUser ? 60 : 0)
                .padding(.trailing, message.isFromUser ? 0 : 60)
                .contextMenu {
                    Button(role: .destructive, action: {
                        deleteMessage()
                    }) {
                        Label("Delete Message", systemImage: "trash")
                    }
                }
            
            if !message.isFromUser {
                Spacer()
            }
        }
    }
    
    private func deleteMessage() {
        // Get message data before deleting from CoreData
        let messageId = message.id?.uuidString ?? ""
        let userId = firebaseAuth.currentUserUID ?? ""
        
        // Get the tangle owner ID from the conversation
        var tangleOwnerId = ""
        if let conversation = message.conversation {
            if conversation.isWithOwnTangle {
                // For own tangle conversations, the user is also the tangle owner
                tangleOwnerId = userId
            } else {
                // For shared tangle conversations, get the tangle owner Firebase UID from appleID field
                tangleOwnerId = conversation.tangle?.user?.appleID ?? ""
            }
        }
        
        // Delete from CoreData first
        viewContext.delete(message)
        
        // Save context
        do {
            try viewContext.save()
            
            // If CoreData deletion succeeds, also delete from Firestore
            if !messageId.isEmpty && !userId.isEmpty && !tangleOwnerId.isEmpty {
                Task {
                    do {
                        try await firestoreService.deleteMessage(
                            messageId: messageId,
                            for: userId,
                            tangleOwnerId: tangleOwnerId
                        )
                        print("Successfully deleted message from Firestore")
                    } catch {
                        print("Error deleting message from Firestore: \(error)")
                        // Note: We don't revert the CoreData deletion even if Firestore fails
                        // This prevents the app from getting stuck with unsynced data
                    }
                }
            }
        } catch {
            print("Error deleting message from CoreData: \(error)")
        }
    }
}

// Messages View
struct MessagesView: View {
    @Environment(\.managedObjectContext) private var viewContext
    
    // Fetch the current user, either the selected test user or default
    @FetchRequest private var users: FetchedResults<User>
    
    // Fetch permissions granted TO the current user
    @FetchRequest private var permissionsReceived: FetchedResults<TanglePermission>
    
    // Reference to parent's state
    @Binding var isSearching: Bool
    @Binding var tanglesSearchText: String
    
    // For testing empty state
    var showEmptyState: Bool
    
    // Firebase UID passed from parent
    let firebaseUID: String
    
    @State private var selectedChat: MessageItem? = nil
    @State private var showingMyTanglesChat: Bool = false
    @State private var refreshTrigger = false // Added to force refresh
    @State private var messagePreviewRefreshTrigger = false // For message preview updates
    
    // Function to sync Firebase displayName to Core Data for current user
    private func syncFirebaseNameToCoreData() {
        guard let firebaseUser = Auth.auth().currentUser else { 
            print("⚠️ MessagesView: Cannot sync - no Firebase user")
            return 
        }
        
        let firebaseUID = firebaseUser.uid
        print("🔍 MessagesView: Attempting to sync name for UID '\(firebaseUID)'")
        
        // Fetch name from Firestore since Firebase Auth displayName can be nil
        Task {
            do {
                let db = Firestore.firestore()
                let userDoc = try await db.collection("users").document(firebaseUID).getDocument()
                
                if userDoc.exists, let userData = userDoc.data(), let firestoreName = userData["name"] as? String {
                    print("🔍 MessagesView: Found Firestore name '\(firestoreName)'")
                    
                    // Update Core Data on main thread
                    await MainActor.run {
                        self.updateCoreDataUserName(firebaseUID: firebaseUID, newName: firestoreName)
                    }
                } else {
                    print("⚠️ MessagesView: No name found in Firestore for UID '\(firebaseUID)'")
                }
            } catch {
                print("❌ MessagesView: Error fetching Firestore user: \(error)")
            }
        }
    }
    
    // Helper function to update Core Data user name
    private func updateCoreDataUserName(firebaseUID: String, newName: String) {
        let fetchRequest: NSFetchRequest<User> = User.fetchRequest()
        fetchRequest.predicate = NSPredicate(format: "appleID == %@", firebaseUID)
        
        do {
            let users = try viewContext.fetch(fetchRequest)
            
            if let coreDataUser = users.first {
                let currentName = coreDataUser.name ?? "nil"
                print("🔍 MessagesView: Found Core Data user with current name '\(currentName)'")
                
                if currentName != newName {
                    print("🔄 MessagesView: Updating Core Data name from '\(currentName)' to '\(newName)'")
                    coreDataUser.name = newName
                    
                    do {
                        try viewContext.save()
                        print("✅ MessagesView: Successfully synced Firestore name to Core Data")
                        
                        // Force UI refresh to show updated name
                        DispatchQueue.main.async {
                            self.refreshTrigger.toggle()
                        }
                    } catch {
                        print("❌ MessagesView: Error saving Core Data: \(error)")
                    }
                } else {
                    print("✅ MessagesView: Names already match, no sync needed")
                }
            } else {
                print("⚠️ MessagesView: No Core Data user found with Firebase UID '\(firebaseUID)'")
            }
        } catch {
            print("❌ MessagesView: Error fetching Core Data user: \(error)")
        }
    }
    
    init(isSearching: Binding<Bool>, tanglesSearchText: Binding<String>, showEmptyState: Bool, firebaseUID: String) {
        self._isSearching = isSearching
        self._tanglesSearchText = tanglesSearchText
        self.showEmptyState = showEmptyState
        self.firebaseUID = firebaseUID
        
        // Check for selected test user in UserDefaults
        if let testUserIdString = UserDefaults.standard.string(forKey: "currentTestUserId"),
           let testUserId = UUID(uuidString: testUserIdString) {
            
            // Set up user fetch request for test user
            let userFetchRequest = NSFetchRequest<User>(entityName: "User")
            userFetchRequest.sortDescriptors = [NSSortDescriptor(keyPath: \User.createdAt, ascending: true)]
            userFetchRequest.predicate = NSPredicate(format: "id == %@", testUserId as CVarArg)
            _users = FetchRequest(fetchRequest: userFetchRequest)
            
            // Set up permissions fetch request for test user
            let permissionsFetchRequest = NSFetchRequest<TanglePermission>(entityName: "TanglePermission")
            permissionsFetchRequest.sortDescriptors = [NSSortDescriptor(keyPath: \TanglePermission.createdAt, ascending: false)]
            permissionsFetchRequest.predicate = NSPredicate(format: "grantedTo.id == %@", testUserId as CVarArg)
            _permissionsReceived = FetchRequest(fetchRequest: permissionsFetchRequest)
            
            print("MessagesView: Using test user with ID: \(testUserId.uuidString)")
        } else {
            // Default user fetch request
            let userFetchRequest = NSFetchRequest<User>(entityName: "User")
            userFetchRequest.sortDescriptors = [NSSortDescriptor(keyPath: \User.createdAt, ascending: true)]
            userFetchRequest.predicate = NSPredicate(format: "ANY tangle.conversations.isWithOwnTangle == YES")
            _users = FetchRequest(fetchRequest: userFetchRequest)
            
            // Default permissions fetch request - will be updated in onAppear
            let permissionsFetchRequest = NSFetchRequest<TanglePermission>(entityName: "TanglePermission")
            permissionsFetchRequest.sortDescriptors = [NSSortDescriptor(keyPath: \TanglePermission.createdAt, ascending: false)]
            permissionsFetchRequest.predicate = NSPredicate(value: false)
            _permissionsReceived = FetchRequest(fetchRequest: permissionsFetchRequest)
        }
    }
    
    // Get current permissions with fresh fetch to bypass @FetchRequest issues
    // ONLY show received permissions (where user is grantedTo) in Messages tab
    private var currentPermissions: [TanglePermission] {
        if let testUserIdString = UserDefaults.standard.string(forKey: "currentTestUserId"),
           let testUserId = UUID(uuidString: testUserIdString) {
            let fetchRequest = NSFetchRequest<TanglePermission>(entityName: "TanglePermission")
            // Only show permissions where current user is the RECIPIENT (grantedTo)
            fetchRequest.predicate = NSPredicate(format: "grantedTo.id == %@", testUserId as CVarArg)
            fetchRequest.sortDescriptors = [NSSortDescriptor(keyPath: \TanglePermission.createdAt, ascending: false)]
            do {
                let results = try viewContext.fetch(fetchRequest)
                print("🔄 FRESH: Found \(results.count) RECEIVED permissions for test user")
                return results
            } catch {
                print("🔄 FRESH ERROR: \(error)")
                return []
            }
        } else if let currentUser = users.first {
            let fetchRequest = NSFetchRequest<TanglePermission>(entityName: "TanglePermission")
            // Only show permissions where current user is the RECIPIENT (grantedTo)
            fetchRequest.predicate = NSPredicate(format: "grantedTo == %@", currentUser)
            fetchRequest.sortDescriptors = [NSSortDescriptor(keyPath: \TanglePermission.createdAt, ascending: false)]
            do {
                let results = try viewContext.fetch(fetchRequest)
                print("🔄 FRESH: Found \(results.count) RECEIVED permissions for default user")
                return results
            } catch {
                print("🔄 FRESH ERROR: \(error)")
                return []
            }
        } else {
            print("🔄 FRESH: No user found")
            return []
        }
    }

    // Convert TanglePermission to MessageItem for display
    private func messageItemsFromPermissions() -> [MessageItem] {
        let freshFetch = currentPermissions
        
        // Check for duplicates by permission ID
        let permissionIds = freshFetch.compactMap { $0.id?.uuidString }
        let uniqueIds = Set(permissionIds)
        
        if permissionIds.count != uniqueIds.count {
            print("⚠️ DUPLICATE PERMISSIONS DETECTED: \(permissionIds.count) total, \(uniqueIds.count) unique")
            
            // Log duplicate IDs for debugging
            let duplicateIds = permissionIds.filter { id in
                permissionIds.filter { $0 == id }.count > 1
            }
            print("🔍 Duplicate permission IDs: \(Set(duplicateIds))")
        }
        
        // Remove duplicates by permission ID
        var seenIds = Set<String>()
        let uniquePermissions = freshFetch.filter { permission in
            guard let id = permission.id?.uuidString else { return false }
            if seenIds.contains(id) {
                return false
            } else {
                seenIds.insert(id)
                return true
            }
        }
        
        print("🔄 CONVERT: Converting \(uniquePermissions.count) unique permissions to message items (was \(freshFetch.count) total)")
        
        // Create a message item for each unique permission
        var messageItems: [MessageItem] = []
        
        for permission in uniquePermissions {
            // Try to get the granter's name
            let grantedByName = permission.grantedBy?.name ?? "Unknown User"
            let tangleName = "\(grantedByName)'s Tangle"
            
            // Get the most recent message from this conversation as preview
            let preview = getSharedTangleMessagePreview(for: permission)
            
            // Create MessageItem with isActive status
            let item = MessageItem(
                senderName: tangleName,
                messagePreview: preview,
                timestamp: "",
                isActive: permission.isActive  // Pass through the active status
            )
            
            messageItems.append(item)
        }
        
        return messageItems
    }
    
    // Update permissions predicate based on current user
    // ONLY show received permissions (where user is grantedTo) in Messages tab
    private func updatePermissionsPredicate() {
        if let testUserIdString = UserDefaults.standard.string(forKey: "currentTestUserId"),
           let testUserId = UUID(uuidString: testUserIdString) {
            // Use test user ID for predicate
            // Show ONLY permissions where this user is the RECIPIENT (grantedTo)
            // This shows Tangles shared WITH you (not ones you've shared to others)
            let predicate = NSPredicate(format: "grantedTo.id == %@", testUserId as CVarArg)
            permissionsReceived.nsPredicate = predicate
            print("Updated permissions predicate for test user: \(testUserId.uuidString) - RECEIVED ONLY")
            
            // Debug: check all TanglePermissions in database
            debugCheckAllPermissions(testUserId: testUserId)
        } else if let currentUser = users.first {
            // Use current user for predicate
            // Show ONLY permissions where this user is the RECIPIENT (grantedTo)
            let predicate = NSPredicate(format: "grantedTo == %@", currentUser)
            permissionsReceived.nsPredicate = predicate
            print("Updated permissions predicate for default user: \(currentUser.id?.uuidString ?? "nil") - RECEIVED ONLY")
            print("User name: \(currentUser.name ?? "nil")")
            
            // Debug: check all TanglePermissions in database for default user
            debugCheckAllPermissions(defaultUser: currentUser)
        } else {
            print("Warning: No user found to update permissions predicate")
        }
        
        // Force the @FetchRequest to refresh by toggling the refresh trigger
        DispatchQueue.main.async {
            refreshTrigger.toggle()
            print("🔄 Toggled refresh trigger to force @FetchRequest update")
        }
    }
    
    // Debug function to check all permissions in database
    private func debugCheckAllPermissions(testUserId: UUID) {
        let fetchRequest: NSFetchRequest<TanglePermission> = TanglePermission.fetchRequest()
        // No predicate - get ALL permissions
        
        do {
            let allPermissions = try viewContext.fetch(fetchRequest)
            print("DEBUG: Found \(allPermissions.count) total permissions in database")
            
            for (index, permission) in allPermissions.enumerated() {
                print("DEBUG: DB Permission \(index):")
                print("  - GrantedBy: \(permission.grantedBy?.name ?? "nil") (ID: \(permission.grantedBy?.id?.uuidString ?? "nil"))")
                print("  - GrantedTo: \(permission.grantedTo?.name ?? "nil") (ID: \(permission.grantedTo?.id?.uuidString ?? "nil"))")
                
                // Check if this permission should match our current user
                let grantedToId = permission.grantedTo?.id
                if grantedToId == testUserId {
                    print("  - MATCH: This permission should be visible to current user")
                } else {
                    print("  - NO MATCH: Permission grantedTo ID doesn't match current user ID")
                }
            }
            
            // Specifically check for the current user's permissions
            let userSpecificRequest: NSFetchRequest<TanglePermission> = TanglePermission.fetchRequest()
            userSpecificRequest.predicate = NSPredicate(format: "grantedTo.id == %@", testUserId as CVarArg)
            
            let userPermissions = try viewContext.fetch(userSpecificRequest)
            print("DEBUG: Direct query found \(userPermissions.count) permissions for user ID \(testUserId.uuidString)")
            
        } catch {
            print("DEBUG ERROR: Failed to fetch all permissions: \(error)")
        }
    }
    
    // Debug function to check all permissions in database for default user
    private func debugCheckAllPermissions(defaultUser: User) {
        let fetchRequest: NSFetchRequest<TanglePermission> = TanglePermission.fetchRequest()
        // No predicate - get ALL permissions
        
        do {
            let allPermissions = try viewContext.fetch(fetchRequest)
            print("DEBUG DEFAULT USER: Found \(allPermissions.count) total permissions in database")
            
            for (index, permission) in allPermissions.enumerated() {
                print("DEBUG DEFAULT USER: DB Permission \(index):")
                print("  - GrantedBy: \(permission.grantedBy?.name ?? "nil") (ID: \(permission.grantedBy?.id?.uuidString ?? "nil"))")
                print("  - GrantedTo: \(permission.grantedTo?.name ?? "nil") (ID: \(permission.grantedTo?.id?.uuidString ?? "nil"))")
                
                // Check if this permission should match our current user
                let matchesAsGrantedTo = permission.grantedTo == defaultUser
                let matchesAsGrantedBy = permission.grantedBy == defaultUser
                
                if matchesAsGrantedTo {
                    print("  - MATCH AS GRANTED TO: This permission should be visible (user is recipient)")
                } else if matchesAsGrantedBy {
                    print("  - MATCH AS GRANTED BY: This permission should be visible (user is sender)")
                } else {
                    print("  - NO MATCH: Permission doesn't involve current user")
                }
            }
            
            // Test the exact predicate being used
            let userSpecificRequest: NSFetchRequest<TanglePermission> = TanglePermission.fetchRequest()
            userSpecificRequest.predicate = NSPredicate(format: "grantedTo == %@ OR grantedBy == %@", defaultUser, defaultUser)
            
            let userPermissions = try viewContext.fetch(userSpecificRequest)
            print("DEBUG DEFAULT USER: Predicate query found \(userPermissions.count) permissions for current user")
            
        } catch {
            print("DEBUG ERROR: Failed to fetch all permissions: \(error)")
        }
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Your note section
            VStack(alignment: .leading, spacing: 0) {
                // Note image and text
                HStack(alignment: .center, spacing: 0) {
                    Image("tangle")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 50, height: 50)
                        .padding(.trailing, -5) // Compensate for PNG whitespace
                    
                    VStack(alignment: .leading, spacing: 3) {
                        Text("My Tangle")
                            .font(.headline)
                            .fontWeight(.medium)
                        
                        // Get the most recent message for preview
                        Text(getMyTangleMessagePreview())
                            .font(.subheadline)
                            .foregroundColor(.gray)
                            .id(messagePreviewRefreshTrigger) // Force refresh when trigger changes
                    }
                    .padding(.leading, 15) // Add some spacing back to maintain alignment
                }
                .padding(.horizontal)
                .padding(.top, 20)
                .padding(.bottom, 20)
                .contentShape(Rectangle())
                .onTapGesture {
                    showingMyTanglesChat = true
                }
            }
            
            // Messages header
            HStack {
                Text("Shared Tangles")
                    .font(.headline)
                    .fontWeight(.bold)
                
                Spacer()
            }
            .padding(.horizontal)
            .padding(.vertical, 12)
            
            // Search bar - only visible when searching
            if isSearching {
                HStack {
                    Image(systemName: "magnifyingglass")
                        .foregroundColor(.gray)
                    
                    TextField("Search Tangles", text: $tanglesSearchText)
                        .font(.system(size: 17))
                    
                    if !tanglesSearchText.isEmpty {
                        Button(action: {
                            tanglesSearchText = ""
                        }) {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundColor(.gray)
                        }
                    }
                }
                .padding(10)
                .background(Color.gray.opacity(0.1))
                .cornerRadius(10)
                .padding(.horizontal)
                .padding(.bottom, 8)
            }
            

            
            // Message list with filtered results
            ScrollView {
                LazyVStack(spacing: 0) {
                    // Important condition check for showing empty state - use fresh permissions instead of @FetchRequest
                    let freshPermissions = currentPermissions
                    let isEmpty = showEmptyState || freshPermissions.isEmpty
                    let _ = print("🚨 UI CONDITION: showEmptyState = \(showEmptyState)")
                    let _ = print("🚨 UI CONDITION: permissionsReceived.count = \(permissionsReceived.count)")
                    let _ = print("🚨 UI CONDITION: freshPermissions.count = \(freshPermissions.count)")
                    let _ = print("🚨 UI CONDITION: isEmpty = \(isEmpty)")
                    let _ = print("🚨 UI CONDITION: isSearching = \(isSearching)")
                    let _ = print("🚨 UI CONDITION: Will show empty state = \(!isSearching && isEmpty)")
                    
                    if !isSearching && isEmpty {
                        // Empty state for no shared Tangles
                        VStack(spacing: 16) {
                            Image(systemName: "person.2.slash")
                                .font(.system(size: 48))
                                .foregroundColor(.gray)
                                .padding(.top, 40)
                            
                            Text("No shared Tangles yet")
                                .font(.headline)
                                .foregroundColor(.gray)
                            
                            Text("Shared Tangles and connections\nwill appear here")
                                .font(.subheadline)
                                .foregroundColor(.gray)
                                .multilineTextAlignment(.center)
                                .padding(.bottom, 40)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 30)
                    } else {
                        // If messages exist, force show them for diagnosis
                        if filteredMessages.isEmpty {
                            // Empty case - no debug text needed
                        } else {
                            ForEach(filteredMessages) { message in
                                MessageRow(message: message)
                                    .onTapGesture {
                                        // With item-based presentation, just setting selectedChat will present the sheet
                                        print("DEBUG: Opening chat for \(message.senderName)")
                                        selectedChat = message
                                    }
                            }
                        }
                    }
                }
            }
        }
        .background(Color(red: 0.98, green: 0.97, blue: 0.96))
        // Use item-based sheet presentation instead of conditional content
        // This guarantees the sheet gets the item directly instead of depending on state
        .sheet(item: $selectedChat, onDismiss: {
            // When the sheet is dismissed, selectedChat is automatically set to nil
            print("DEBUG: Chat sheet dismissed - refreshing message preview")
            refreshMessagePreview()
        }) { chatItem in
            // The chatItem is directly passed to the view constructor
            ChatView(contact: chatItem)
                    .interactiveDismissDisabled()
                .id(chatItem.id) // Force view recreation when the contact changes
        }
        .sheet(isPresented: $showingMyTanglesChat, onDismiss: {
            print("DEBUG: My Tangle chat sheet dismissed - refreshing message preview")
            refreshMessagePreview()
        }) {
            MyTanglesChatView(firebaseUID: firebaseUID)
                .interactiveDismissDisabled()
        }
        .onAppear {
            print("📱 MessagesView appeared - setting up permissions and notifications")
            
            // Sync Firebase displayName to Core Data when MessagesView appears
            syncFirebaseNameToCoreData()
            
            // Update permissions fetch request based on current user
            updatePermissionsPredicate()
            
            // Add a small delay to ensure any Core Data changes from previous views have settled
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                print("🔄 MessagesView: Double-checking permissions after brief delay")
                if permissionsReceived.isEmpty && !currentPermissions.isEmpty {
                    print("🚨 MessagesView: @FetchRequest empty but currentPermissions has data - refreshing predicate")
                    updatePermissionsPredicate()
                }
            }
            
            // Reduced Core Data refresh - only when needed
            // viewContext.refreshAllObjects() // Commented out to reduce excessive refreshing
            
            // Remove any existing observers first to avoid duplicates
            NotificationCenter.default.removeObserver(
                self,
                name: NSNotification.Name("TestUserChanged"),
                object: nil
            )
            NotificationCenter.default.removeObserver(
                self,
                name: NSNotification.Name("TangleSharingCompleted"),
                object: nil
            )
            NotificationCenter.default.removeObserver(
                self,
                name: NSNotification.Name("TanglePermissionDeleted"),
                object: nil
            )
            
            // Register for notification about user changes
            NotificationCenter.default.addObserver(
                forName: NSNotification.Name("TestUserChanged"),
                object: nil,
                queue: .main
            ) { [self] _ in
                print("📨 MessagesView received notification that test user changed")
                updatePermissionsPredicate()
            }
            
            // Register for notification when sharing happens
            NotificationCenter.default.addObserver(
                forName: NSNotification.Name("TangleSharingCompleted"),
                object: nil,
                queue: .main
            ) { [self] _ in
                print("📨 MessagesView received notification that sharing completed")
                
                // For new sharing events, we need a targeted refresh to ensure immediate UI update
                print("🔄 SHARING EVENT: Forcing targeted Core Data refresh for new permission")
                viewContext.refreshAllObjects()
                
                updatePermissionsPredicate() // Direct update instead of forceRefresh()
            }
            
            // Register for notification when permission is deleted
            NotificationCenter.default.addObserver(
                forName: NSNotification.Name("TanglePermissionDeleted"),
                object: nil,
                queue: .main
            ) { [self] _ in
                print("📨 MessagesView received notification that permission was deleted")
                updatePermissionsPredicate() // Direct update instead of forceRefresh()
            }
            
            // Register for notification when permission is revoked during chat
            NotificationCenter.default.addObserver(
                forName: NSNotification.Name("TanglePermissionRevoked"),
                object: nil,
                queue: .main
            ) { [self] _ in
                print("📨 MessagesView received notification that permission was revoked in chat")
                // Minimal update to ensure revoked tangles remain visible in the list
                // without disrupting the active ChatView
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    print("🔄 REVOCATION: Updating permissions predicate to maintain revoked tangle visibility")
                    updatePermissionsPredicate()
                    refreshMessagePreview()
                    refreshTrigger.toggle()
                    print("✅ MessagesView: Permissions predicate updated for revoked tangle visibility")
                }
            }
            
            // Register for notification when profile view affects permissions
            NotificationCenter.default.addObserver(
                forName: NSNotification.Name("TangleProfileViewSyncCompleted"),
                object: nil,
                queue: .main
            ) { [self] _ in
                print("📨 MessagesView received notification that profile sync completed")
                // Refresh permissions after profile view sync operations
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                    print("🔄 PROFILE SYNC: Updating permissions predicate after profile operations")
                    updatePermissionsPredicate()
                    refreshTrigger.toggle()
                }
            }
            
            print("✅ MessagesView notification observers registered")
        }
        .onDisappear {
            // Remove observers to avoid memory leaks
            NotificationCenter.default.removeObserver(
                self,
                name: NSNotification.Name("TestUserChanged"),
                object: nil
            )
            NotificationCenter.default.removeObserver(
                self,
                name: NSNotification.Name("TangleSharingCompleted"),
                object: nil
            )
            NotificationCenter.default.removeObserver(
                self,
                name: NSNotification.Name("TanglePermissionDeleted"),
                object: nil
            )
            NotificationCenter.default.removeObserver(
                self,
                name: NSNotification.Name("TanglePermissionRevoked"),
                object: nil
            )
            NotificationCenter.default.removeObserver(
                self,
                name: NSNotification.Name("TangleProfileViewSyncCompleted"),
                object: nil
            )
        }
        .onChange(of: refreshTrigger) { _, _ in
            print("🔄 Refresh trigger fired - updating UI")
            // Reduced Core Data refreshing - only refresh when absolutely necessary
            // viewContext.refreshAllObjects() // Commented out to reduce excessive refreshing
            
            // Check permissions after a brief delay to allow Core Data to settle
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                print("🔄 Checking permissions after refresh...")
                if permissionsReceived.isEmpty {
                    print("🚨 @FetchRequest still empty after refresh - trying manual reset")
                    // Try to force a view refresh by updating the predicate again
                    if let currentUser = users.first {
                        let predicate = NSPredicate(format: "grantedTo == %@ OR grantedBy == %@", currentUser, currentUser)
                        permissionsReceived.nsPredicate = predicate
                        print("🔄 Manually reset predicate")
                    }
                } else {
                    print("✅ @FetchRequest now has \(permissionsReceived.count) permissions")
                }
            }
        }
    }
    
    // Refresh message preview by toggling trigger
    private func refreshMessagePreview() {
        print("🔄 Refreshing message preview")
        // Reduced Core Data refresh - toggle trigger is usually sufficient
        // viewContext.refreshAllObjects() // Commented out to reduce excessive refreshing
        
        // Toggle the refresh trigger to force SwiftUI to re-evaluate the preview
        messagePreviewRefreshTrigger.toggle()
        
        // Also trigger after a slight delay to ensure Core Data has processed changes
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            self.messagePreviewRefreshTrigger.toggle()
            print("✅ Message preview refresh completed")
        }
    }
    
    // Force refresh of permissions
    private func forceRefresh() {
        print("🔄 Forcing refresh of permissions")
        
        // Simplified refresh - just update the predicate without excessive Core Data refreshes
        if let testUserIdString = UserDefaults.standard.string(forKey: "currentTestUserId"),
           let testUserId = UUID(uuidString: testUserIdString) {
            
            print("🔍 Refreshing permissions for test user: \(testUserId)")
            
            // Debug: Check all TanglePermissions directly
            debugCheckAllPermissions(testUserId: testUserId)
            
            // Update the predicate immediately without clearing
            let predicate = NSPredicate(format: "grantedTo.id == %@ AND grantedBy.id != %@", 
                                        testUserId as CVarArg, testUserId as CVarArg)
            permissionsReceived.nsPredicate = predicate
            print("✅ Updated predicate for test user")
            
        } else {
            print("🔍 Refreshing permissions for default user")
            updatePermissionsPredicate()
        }
        
        // Single UI refresh trigger instead of multiple delayed ones
        DispatchQueue.main.async {
            self.refreshTrigger.toggle()
        }
    }
    
    // Filtered messages based on search text
    private var filteredMessages: [MessageItem] {
        // Get messages from fresh permissions fetch instead of @FetchRequest
        let messages = messageItemsFromPermissions()
        
        if showEmptyState {
            return []
        } else if tanglesSearchText.isEmpty {
            return messages
        } else {
            let filtered = messages.filter { message in
                // Search in both name and message preview
                message.senderName.lowercased().contains(tanglesSearchText.lowercased()) ||
                message.messagePreview.lowercased().contains(tanglesSearchText.lowercased())
            }
            return filtered
        }
    }
    
    // Add this function to the MessagesView struct
    
    // Get the message preview text for My Tangle
    private func getMyTangleMessagePreview() -> String {
        // Get the current user from the existing fetch request
        guard let currentUser = users.first else {
            return "Start a conversation with your Tangle"
        }
        
        // Find the user's own Tangle conversation
        let fetchRequest: NSFetchRequest<TangleConversation> = TangleConversation.fetchRequest()
        fetchRequest.predicate = NSPredicate(format: "isWithOwnTangle == YES AND user == %@", currentUser)
        fetchRequest.fetchLimit = 1
        
        do {
            let conversations = try viewContext.fetch(fetchRequest)
            
            if let myConversation = conversations.first {
                // Find the most recent message in this conversation
                let messageRequest: NSFetchRequest<Message> = Message.fetchRequest()
                messageRequest.predicate = NSPredicate(format: "conversation == %@", myConversation)
                messageRequest.sortDescriptors = [NSSortDescriptor(keyPath: \Message.timestamp, ascending: false)]
                messageRequest.fetchLimit = 1
                
                let messages = try viewContext.fetch(messageRequest)
                
                if let lastMessage = messages.first, let content = lastMessage.content {
                    // Return a truncated preview of the message
                    let previewText = content.trimmingCharacters(in: .whitespacesAndNewlines)
                    if previewText.count > 30 {
                        return previewText.prefix(30) + "..."
                    } else {
                        return previewText
                    }
                }
            }
            
            // Fallback if no messages found
            return "Start a conversation with your Tangle"
            
        } catch {
            print("Error fetching message preview: \(error)")
            return "How can I help you today?"
        }
    }
    
    // Get the message preview text for a shared Tangle
    private func getSharedTangleMessagePreview(for permission: TanglePermission) -> String {
        // Find the conversation between current user and this shared tangle
        let fetchRequest: NSFetchRequest<TangleConversation> = TangleConversation.fetchRequest()
        
        guard let currentUser = permission.grantedTo, let sharedTangle = permission.tangle else {
            return "Chat with shared Tangle"
        }
        
        fetchRequest.predicate = NSPredicate(format: "user == %@ AND tangle == %@ AND isWithOwnTangle == NO", 
                                            currentUser, sharedTangle)
        fetchRequest.fetchLimit = 1
        
        do {
            let conversations = try viewContext.fetch(fetchRequest)
            
            if let conversation = conversations.first {
                // Find the most recent message in this conversation
                let messageRequest: NSFetchRequest<Message> = Message.fetchRequest()
                messageRequest.predicate = NSPredicate(format: "conversation == %@", conversation)
                messageRequest.sortDescriptors = [NSSortDescriptor(keyPath: \Message.timestamp, ascending: false)]
                messageRequest.fetchLimit = 1
                
                let messages = try viewContext.fetch(messageRequest)
                
                if let lastMessage = messages.first, let content = lastMessage.content {
                    // Return a truncated preview of the message
                    let previewText = content.trimmingCharacters(in: .whitespacesAndNewlines)
                    if previewText.count > 30 {
                        return previewText.prefix(30) + "..."
                    } else {
                        return previewText
                    }
                }
            }
            
            // Fallback if no conversation or messages found
            if let grantedByName = permission.grantedBy?.name {
                return "Chat with \(grantedByName)'s Tangle"
            } else {
                return "Chat with shared Tangle"
            }
            
        } catch {
            print("Error fetching shared tangle message preview: \(error)")
            return "Chat with shared Tangle"
        }
    }
}

// Message row component
struct MessageRow: View {
    let message: MessageItem
    
    // Get the appropriate tangle image for each contact
    var tangleImage: String {
        // Extract user name from "User Name's Tangle" format
        let userName = message.senderName.replacingOccurrences(of: "'s Tangle", with: "")
        return getTangleImageForUser(userName)
    }
    
    // Helper function to get a consistent tangle image for any user based on their name
    private func getTangleImageForUser(_ userName: String) -> String {
        // Return default tangle for empty names
        guard !userName.isEmpty else { return "tangle" }
        
        // Use hash of the user's name to consistently assign a tangle image
        let hash = abs(userName.hashValue)
        let tangleNumber = (hash % 7) + 1  // Will give us 1-7
        
        return "tangle_\(tangleNumber)"
    }
    
    var body: some View {
        HStack(spacing: 0) {
            // Avatar
            Image(tangleImage)
                .resizable()
                .scaledToFit()
                .frame(width: 50, height: 50)
                .padding(.trailing, -5) // Compensate for PNG whitespace
                .opacity(message.isActive ? 1.0 : 0.5) // Dim inactive avatars
            
            // Message content
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                Text(message.senderName)
                    .font(.headline)
                    .fontWeight(.medium)
                        .foregroundColor(message.isActive ? .primary : .gray)
                    
                    if !message.isActive {
                        Text("(Access Revoked)")
                            .font(.caption)
                            .foregroundColor(.red)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.red.opacity(0.1))
                            .cornerRadius(4)
                    }
                }
                
                HStack {
                    Text(message.isActive ? message.messagePreview : "Chat disabled - access revoked")
                        .font(.subheadline)
                        .foregroundColor(.gray)
                        .opacity(message.isActive ? 1.0 : 0.7)
                    
                    if !message.timestamp.isEmpty {
                        Text("·")
                            .foregroundColor(.gray)
                        
                        Text(message.timestamp)
                            .font(.subheadline)
                            .foregroundColor(.gray)
                    }
                }
            }
            .padding(.leading, 15) // Add some spacing back to maintain alignment
            
            Spacer()
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 16)
        .opacity(message.isActive ? 1.0 : 0.8) // Slightly dim the entire row for inactive permissions
    }
}

// My Tangle Chat View
struct MyTanglesChatView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.managedObjectContext) private var viewContext
    
    let firebaseUID: String
    
    // Fetch User entity
    @FetchRequest private var users: FetchedResults<User>
    
    // Fetch messages for the current user's tangle conversation
    @FetchRequest private var messages: FetchedResults<Message>
    
    // Sample messages for the conversation
    @State private var newMessage: String = ""
    @FocusState private var isInputFocused: Bool
    @State private var showingTangleProfile: Bool = false
    @State private var isGeneratingResponse: Bool = false
    
    // Add a state variable to force view refresh
    @State private var hasLoadedMessages: Bool = false
    
    // Create an instance of the API service instead of OpenAI
    @StateObject private var apiService = APIService()
    
    // Add Firestore and Firebase Auth services for message syncing
    @StateObject private var firestoreService = FirestoreService()
    @StateObject private var firebaseAuth = FirebaseAuthService()
    
    // Get the current conversation
    private var conversation: TangleConversation? {
        // Check if we have a conversation with the user's tangle
        if let user = users.first, let tangle = user.tangle {
            // Find or create a conversation with the user's own tangle
            let fetchRequest: NSFetchRequest<TangleConversation> = TangleConversation.fetchRequest()
            fetchRequest.predicate = NSPredicate(format: "isWithOwnTangle == YES AND user == %@", user)
            fetchRequest.fetchLimit = 1
            
            do {
                let results = try viewContext.fetch(fetchRequest)
                if let conversation = results.first {
                    print("Found existing conversation: \(conversation.id?.uuidString ?? "nil")")
                    return conversation
                } else {
                    // Create a new conversation
                    let conversation = TangleConversation(context: viewContext)
                    conversation.id = UUID()
                    conversation.isWithOwnTangle = true
                    conversation.lastUpdated = Date()
                    conversation.user = user
                    conversation.tangle = tangle
                    
                    try viewContext.save()
                    print("Created new conversation: \(conversation.id?.uuidString ?? "nil")")
                    return conversation
                }
            } catch {
                print("Error getting or creating conversation: \(error)")
            }
        }
        return nil
    }
    
    init(firebaseUID: String = "") {
        self.firebaseUID = firebaseUID
        
        // Check for selected test user in UserDefaults
        if let testUserIdString = UserDefaults.standard.string(forKey: "currentTestUserId"),
           let testUserId = UUID(uuidString: testUserIdString) {
            
            // Set up user fetch request for test user
            let userFetchRequest = NSFetchRequest<User>(entityName: "User")
            userFetchRequest.sortDescriptors = [NSSortDescriptor(keyPath: \User.createdAt, ascending: true)]
            userFetchRequest.predicate = NSPredicate(format: "id == %@", testUserId as CVarArg)
            _users = FetchRequest(fetchRequest: userFetchRequest)
            
            print("MyTanglesChatView: Using test user with ID: \(testUserId.uuidString)")
        } else {
            // Default user fetch request
            let userFetchRequest = NSFetchRequest<User>(entityName: "User")
            userFetchRequest.sortDescriptors = [NSSortDescriptor(keyPath: \User.createdAt, ascending: true)]
            userFetchRequest.predicate = NSPredicate(format: "ANY tangle.conversations.isWithOwnTangle == YES")
            _users = FetchRequest(fetchRequest: userFetchRequest)
        }
        
        // Create a fetch request for messages belonging to the user's own tangle conversation
        let fetchRequest: NSFetchRequest<Message> = Message.fetchRequest()
        
        // Sort by timestamp
        fetchRequest.sortDescriptors = [NSSortDescriptor(keyPath: \Message.timestamp, ascending: true)]
        
        // We'll use an always-false predicate at first, then update it in onAppear
        // This prevents unnecessary fetches before we have the conversation object
        fetchRequest.predicate = NSPredicate(value: false)
        
        // Initialize the fetch request with caching enabled
        _messages = FetchRequest(fetchRequest: fetchRequest)
    }
    
    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                // Custom header
                HStack {
                    // Avatar and name on left
                    HStack(spacing: 0) {
                        Image("tangle")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 28, height: 28)
                            .padding(.trailing, -3) // Compensate for PNG whitespace
                        
                        HStack(spacing: 4) {
                            Text("My Tangle")
                                .font(.headline)
                            
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundColor(.gray)
                        }
                        .padding(.leading, 8) // Add some spacing back to maintain alignment
                        .contentShape(Rectangle())
                        .onTapGesture {
                            showingTangleProfile = true
                        }
                    }
                    
                    Spacer()
                    
                    // Done button on right
                    Button(action: { dismiss() }) {
                        Text("Done")
                            .fontWeight(.semibold)
                            .foregroundColor(.blue)
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 12)
                .background(Color(red: 0.98, green: 0.97, blue: 0.96))
                .shadow(color: Color.black.opacity(0.05), radius: 2, x: 0, y: 1)
                
                // Chat messages or empty state
                if !hasLoadedMessages || messages.isEmpty {
                    VStack(spacing: 20) {
                        Image(systemName: "bubble.left.and.bubble.right")
                            .font(.system(size: 48))
                            .foregroundColor(.gray)
                            .padding(.top, 60)
                        
                        Text("No conversations yet")
                            .font(.title2)
                            .fontWeight(.semibold)
                        
                        Text("This is your private space to reflect, ask questions, and get insights from your Tangle. Start a conversation to see how your writing shapes your Tangle's responses.")
                            .font(.body)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollViewReader { scrollProxy in
                    ScrollView {
                        LazyVStack(spacing: 12) {
                            ForEach(messages) { message in
                                MessageBubble(message: message)
                                        .id(message.id) // Add ID for scrolling
                            }
                                
                                // Invisible anchor for scrolling
                                Color.clear
                                    .frame(height: 1)
                                    .id("bottom-anchor")
                        }
                        .padding(.horizontal)
                        .padding(.top, 8)
                            .padding(.bottom, 20) // Add bottom padding for scroll comfort
                    }
                    .background(Color(red: 0.98, green: 0.97, blue: 0.96))
                        .onChange(of: messages.count) { _, _ in
                            // Scroll to the bottom anchor when messages change
                            withAnimation {
                                scrollProxy.scrollTo("bottom-anchor", anchor: .bottom)
                            }
                        }
                        .onAppear {
                            // Scroll to bottom when view first appears
                            // Small delay to ensure content is rendered
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                                withAnimation {
                                    scrollProxy.scrollTo("bottom-anchor", anchor: .bottom)
                                }
                            }
                        }
                    }
                }
                
                // Message input area
                HStack(alignment: .bottom, spacing: 12) {
                    // Multi-line text input with proper sizing
                    if #available(iOS 16.0, *) {
                        TextField("Message...", text: $newMessage, axis: .vertical)
                            .lineLimit(1...5) // Grows from 1 to 5 lines
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                        .background(Color.gray.opacity(0.15))
                        .cornerRadius(20)
                        .focused($isInputFocused)
                    } else {
                        // Fallback for iOS 15 and earlier
                        ZStack(alignment: .topLeading) {
                            // Invisible text to calculate height
                            Text(newMessage.isEmpty ? "Message..." : newMessage)
                                .font(.system(size: 17))
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                                .opacity(0)
                                .lineLimit(5)
                                .fixedSize(horizontal: false, vertical: true)
                                .background(GeometryReader { geometry in
                                    Color.clear.preference(key: ViewHeightKey.self, value: geometry.size.height)
                                })
                            
                            TextEditor(text: $newMessage)
                                .font(.system(size: 17))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .scrollContentBackground(.hidden)
                                .frame(minHeight: 36, maxHeight: 120)
                                .background(Color.gray.opacity(0.15))
                                .cornerRadius(20)
                                .focused($isInputFocused)
                                .overlay(
                                    Group {
                                        if newMessage.isEmpty {
                                            Text("Message...")
                                                .font(.system(size: 17))
                                                .foregroundColor(.gray)
                                                .padding(.horizontal, 16)
                                                .padding(.vertical, 10)
                                                .allowsHitTesting(false)
                                        }
                                    },
                                    alignment: .topLeading
                                )
                        }
                    }
                    
                    if isGeneratingResponse {
                        // Show loading spinner when generating response
                        ProgressView()
                            .progressViewStyle(CircularProgressViewStyle())
                            .frame(width: 28, height: 28)
                            .padding(.trailing, 4)
                    } else {
                        // Show the send button when not loading
                    Button(action: sendMessage) {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 28))
                            .foregroundColor(.blue)
                    }
                    .disabled(newMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 12)
                .background(Color(red: 0.98, green: 0.97, blue: 0.96))
                .shadow(color: Color.black.opacity(0.05), radius: 5, x: 0, y: -2)
            }
        }
        .colorScheme(.light)
        .sheet(isPresented: $showingTangleProfile) {
            TangleProfileView(isOwnTangle: true, tangleName: "", showEmptyStates: false)
        }
        .onAppear {
            // Update the fetch request to get messages for this conversation
            if let conversation = self.conversation {
                // Use a direct comparison predicate to ensure we get the right messages
                let predicate = NSPredicate(format: "conversation == %@", conversation)
                messages.nsPredicate = predicate
                
                print("Fetching messages for conversation: \(conversation.id?.uuidString ?? "nil"), found \(messages.count) messages")
                
                // Create welcome message if this is a new conversation with no messages
                if messages.isEmpty {
                    createWelcomeMessage()
                }
                
                // Force view refresh
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    self.hasLoadedMessages = true
                    print("Updated hasLoadedMessages to true, message count: \(messages.count)")
                }
            }
        }
        .onDisappear {
            // Reset state when view disappears
            hasLoadedMessages = false
        }
        .onChange(of: messages.count) { _, _ in
            print("Messages count changed to: \(messages.count)")
            if messages.count > 0 {
                hasLoadedMessages = true
            } else if hasLoadedMessages {
                // If we previously had messages loaded but now have zero, 
                // this might indicate the predicate got broken by a Core Data refresh
                print("⚠️ ChatView: Message count dropped to zero unexpectedly - checking predicate")
                if let conversation = self.conversation {
                    let predicate = NSPredicate(format: "conversation == %@", conversation)
                    messages.nsPredicate = predicate
                    print("🔄 ChatView: Refreshed message predicate due to unexpected zero count")
                }
            }
        }
    }
    
    func sendMessage() {
        guard !newMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        
        if let conversation = self.conversation {
            // Create user message
            createMessage(content: newMessage, isFromUser: true, in: conversation)
            
            // Clear input field
            let messageText = newMessage
            newMessage = ""
            
            // Set generating state
            isGeneratingResponse = true
            
            // Generate AI response
            Task {
                if let user = users.first {
                    do {
                        // Get all journal entries for context
                        let fetchRequest: NSFetchRequest<JournalEntry> = JournalEntry.fetchRequest()
                        fetchRequest.predicate = NSPredicate(format: "user == %@", user)
                        // let journalEntries = try viewContext.fetch(fetchRequest)
                        
                        // Prepare messages for Cloud Functions
                        let messages = [
                            ["role": "user", "content": messageText]
                        ]
                        
                        // Get user's Firebase ID (the authenticated user ID)
                        let tangleOwnerId = firebaseUID
                        
                        // Validate Firebase UID before proceeding
                        guard !tangleOwnerId.isEmpty else {
                            print("❌ No Firebase UID available for personal Tangle")
                            await MainActor.run {
                                let errorResponse = "I'm having trouble connecting right now. Please try again later."
                                createMessage(content: errorResponse, isFromUser: false, in: conversation)
                                isGeneratingResponse = false
                            }
                            return
                        }
                        
                        // Call API Service
                        let result = try await apiService.chat(
                            messages: messages,
                            tangleOwnerId: tangleOwnerId
                        )
                        
                        // Update UI on main thread
                        await MainActor.run {
                            // Add the AI response as a message
                            createMessage(content: result.message, isFromUser: false, in: conversation)
                            isGeneratingResponse = false
                        }
                    } catch {
                        // Handle errors
                        print("Error generating Tangle response: \(error)")
                        
                        // Fall back to default response
                        await MainActor.run {
                            let fallbackResponse = "I'm having trouble connecting with your thoughts right now. Let's try again in a moment."
                            createMessage(content: fallbackResponse, isFromUser: false, in: conversation)
                            isGeneratingResponse = false
                        }
                    }
                } else {
                    // Fall back to hardcoded responses if user not found
                    await MainActor.run {
                        let fallbackResponse = getDefaultTangleResponse(to: messageText)
                        createMessage(content: fallbackResponse, isFromUser: false, in: conversation)
                        isGeneratingResponse = false
                    }
                }
            }
        }
    }
    
    // Fall back to this if the API is unavailable
    func getDefaultTangleResponse(to userMessage: String) -> String {
        // In a real app, this would connect to an AI service
        // For now, we'll use simple pattern matching for demo purposes
        
        let userMessageLower = userMessage.lowercased()
        
        // Simple pattern matching
        if userMessageLower.contains("hello") || userMessageLower.contains("hi") {
            return "Hello! It's nice to chat with you. How can I help you reflect today?"
        } else if userMessageLower.contains("how are you") {
            return "I'm here to help you explore your thoughts and feelings. How are you doing today?"
        } else if userMessageLower.contains("help") {
            return "I can help you reflect on your journal entries, explore your thoughts, or just chat. What's on your mind?"
        } else if userMessageLower.contains("thinking") || userMessageLower.contains("thought") {
            return "Your thoughts are important. In your past writing, you've often reflected on similar themes. Would you like to explore this further?"
        } else if userMessageLower.contains("career") {
            return "Based on your past entries, you value creativity and work-life balance in your career choices. Have your priorities changed recently?"
        } else if userMessageLower.contains("feeling") || userMessageLower.contains("feel") {
            return "Your feelings are valid. I notice you often write about finding balance between your emotions and logical thinking. How are you managing that balance now?"
        } else {
            // Default responses
        let responses = [
            "Based on your past writing, you might think about this differently...",
            "Your perspective has typically been more optimistic about these types of situations.",
            "You've written about similar topics before with a different angle.",
            "This seems to align with your values around authenticity and growth.",
            "Would you like me to recall what you've previously expressed about this topic?"
        ]
        return responses.randomElement() ?? responses[0]
    }
    }
    
    // Create a new message in CoreData (MyTanglesChatView version)
    private func createMessage(content: String, isFromUser: Bool, in conversation: TangleConversation) {
        let message = Message(context: viewContext)
        message.id = UUID()
        message.content = content
        message.isFromUser = isFromUser
        message.timestamp = Date()
        message.conversation = conversation
        
        // Update conversation lastUpdated time
        conversation.lastUpdated = Date()
        
        // Save to CoreData
        do {
            try viewContext.save()
            print("Message saved successfully: \(message.id?.uuidString ?? "nil") in conversation: \(conversation.id?.uuidString ?? "nil")")
            
            // Force refresh the @FetchRequest by re-setting the predicate
            DispatchQueue.main.async {
                let predicate = NSPredicate(format: "conversation == %@", conversation)
                self.messages.nsPredicate = predicate
                print("🔄 Manually refreshed MyTanglesChatView messages fetch request, now showing \(self.messages.count) messages")
            }
            
            // Also save to Firestore
            Task {
                do {
                    guard let userId = firebaseAuth.currentUserUID else {
                        print("No authenticated user for Firestore save")
                        return
                    }
                    
                    let tangleOwnerId: String
                    if conversation.isWithOwnTangle {
                        tangleOwnerId = userId
                    } else {
                        // For shared tangles, use the Firebase UID from the appleID field
                        guard let ownerFirebaseUID = conversation.tangle?.user?.appleID else {
                            print("Cannot determine tangle owner Firebase UID for Firestore save")
                            return
                        }
                        tangleOwnerId = ownerFirebaseUID
                    }
                    
                    try await firestoreService.saveMessage(message, for: userId, tangleOwnerId: tangleOwnerId)
                    print("Message also saved to Firestore: \(message.id?.uuidString ?? "nil")")
                } catch {
                    print("Error saving message to Firestore: \(error)")
                }
            }
        } catch {
            print("Error creating message: \(error)")
        }
    }
    
    // Create welcome message for new conversations
    private func createWelcomeMessage() {
        if let conversation = self.conversation {
            let welcomeMessage = "Hi there! I'm your Tangle - I can help you reflect on your thoughts based on your past writing. How are you feeling today?"
            createMessage(content: welcomeMessage, isFromUser: false, in: conversation)
        }
    }
}

// Tangle Profile View - Wikipedia-style profile page
struct TangleProfileView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.managedObjectContext) private var viewContext
    
    let isOwnTangle: Bool
    let tangleName: String
    
    // For testing empty states
    var showEmptyStates: Bool
    
    // Fetch the current user
    @FetchRequest private var users: FetchedResults<User>
    
    // Fetch TanglePermissions granted by the current user
    @FetchRequest private var permissionsGranted: FetchedResults<TanglePermission>
    
    // Settings sheet
    @State private var showSettings: Bool = false
    
    // State for adding new connections
    @State private var showingAddConnectionSheet: Bool = false
    
    // Track when we need to refresh connections
    @State private var refreshTrigger: Bool = false
    
    // Add FirestoreService for syncing deletions
    @StateObject private var firestoreService = FirestoreService()
    
    // Add FirebaseAuth for getting current user ID
    @StateObject private var firebaseAuth = FirebaseAuthService()
    
    // Computed property to get the display name (prefer Core Data which should be synced)
    private var firebaseDisplayName: String {
        // Use the Core Data name which should be synced with Firestore
        if let currentUser = currentUser, let name = currentUser.name, !name.isEmpty {
            return name
        }
        return "User"
    }
    
    // Function to fix duplicate users by merging placeholder users with real users
    private func fixDuplicateUsers() {
        let fetchRequest: NSFetchRequest<User> = User.fetchRequest()
        
        do {
            let allUsers = try viewContext.fetch(fetchRequest)
            print("🔧 TangleProfileView: Fixing duplicate users...")
            
            // Special case: Handle "Muyi Xiao" and "User (AbyICFaK)" merge
            let muyiUser = allUsers.first { $0.name == "Muyi Xiao" }
            let abyicfakUser = allUsers.first { $0.name == "User (AbyICFaK)" }
            
            print("🔍 Looking for special case users:")
            print("  - Muyi Xiao: \(muyiUser != nil ? "FOUND" : "NOT FOUND")")
            print("  - User (AbyICFaK): \(abyicfakUser != nil ? "FOUND" : "NOT FOUND")")
            
            if let muyi = muyiUser, let placeholder = abyicfakUser {
                print("🔧 Special case: Merging 'Muyi Xiao' with 'User (AbyICFaK)'")
                print("  - Muyi current appleID: '\(muyi.appleID ?? "nil")'")
                print("  - Placeholder appleID: '\(placeholder.appleID ?? "nil")'")
                
                // Transfer Firebase UID from placeholder to real user
                if let placeholderAppleID = placeholder.appleID, !placeholderAppleID.isEmpty {
                    print("🔧 Setting 'Muyi Xiao' appleID to '\(placeholderAppleID)'")
                    muyi.appleID = placeholderAppleID
                    
                    // Transfer tangle if needed
                    if muyi.tangle == nil && placeholder.tangle != nil {
                        print("🔧 Transferring tangle from placeholder to Muyi")
                        muyi.tangle = placeholder.tangle
                        placeholder.tangle?.user = muyi
                    }
                    
                    // Update any permissions that reference the placeholder
                    print("🔧 Updating permissions for merged user")
                    updatePermissionsForMergedUser(from: placeholder, to: muyi)
                    
                    // Delete the placeholder user
                    viewContext.delete(placeholder)
                    print("🔧 Deleted placeholder user 'User (AbyICFaK)'")
                } else {
                    print("⚠️ Placeholder user has no Firebase UID to transfer")
                }
            } else {
                if muyiUser == nil {
                    print("⚠️ Could not find user 'Muyi Xiao'")
                }
                if abyicfakUser == nil {
                    print("⚠️ Could not find user 'User (AbyICFaK)'")
                }
            }
            
            // Group users by their base name (removing placeholder suffixes)
            var userGroups: [String: [User]] = [:]
            
            for user in allUsers {
                guard let name = user.name else { continue }
                
                // Skip if this user was already deleted in the special case above
                if user.isDeleted { continue }
                
                // Extract base name (remove " (xxxxx)" suffix if present)
                let baseName: String
                if name.contains(" (") && name.hasSuffix(")") {
                    // This is a placeholder name like "User (AbyICFaK)"
                    if let range = name.range(of: " (") {
                        baseName = String(name[..<range.lowerBound])
                    } else {
                        baseName = name
                    }
                } else {
                    baseName = name
                }
                
                if userGroups[baseName] == nil {
                    userGroups[baseName] = []
                }
                userGroups[baseName]?.append(user)
            }
            
            // Look for groups with multiple users
            for (baseName, users) in userGroups {
                if users.count > 1 {
                    print("🔧 Found \(users.count) users for base name '\(baseName)':")
                    
                    // Find the real user (has proper name without placeholder format) and placeholder users
                    var realUser: User?
                    var placeholderUsers: [User] = []
                    
                    for user in users {
                        let userName = user.name ?? ""
                        if userName.contains(" (") && userName.hasSuffix(")") {
                            // This is a placeholder user
                            placeholderUsers.append(user)
                            print("  - Placeholder: '\(userName)', appleID: '\(user.appleID ?? "nil")'")
                        } else {
                            // This is likely the real user
                            realUser = user
                            print("  - Real user: '\(userName)', appleID: '\(user.appleID ?? "nil")'")
                        }
                    }
                    
                    // If we have a real user and placeholder users, merge them
                    if let realUser = realUser, !placeholderUsers.isEmpty {
                        for placeholder in placeholderUsers {
                            if let placeholderAppleID = placeholder.appleID, !placeholderAppleID.isEmpty {
                                print("🔧 Merging: Setting real user '\(realUser.name ?? "")' appleID to '\(placeholderAppleID)'")
                                realUser.appleID = placeholderAppleID
                                
                                // Transfer any other important data from placeholder to real user
                                if realUser.tangle == nil && placeholder.tangle != nil {
                                    realUser.tangle = placeholder.tangle
                                    placeholder.tangle?.user = realUser
                                }
                                
                                // Update any permissions that reference the placeholder
                                updatePermissionsForMergedUser(from: placeholder, to: realUser)
                                
                                // Delete the placeholder user
                                viewContext.delete(placeholder)
                                print("🔧 Deleted placeholder user '\(placeholder.name ?? "")'")
                            }
                        }
                    }
                }
            }
            
            // Save changes
            try viewContext.save()
            print("✅ TangleProfileView: Successfully fixed duplicate users")
            
            // After fixing duplicates, sync names from Firestore for all users with Firebase UIDs
            syncAllFirebaseNamesFromFirestore()
            
            // Clean up any remaining placeholder users
            cleanupAllPlaceholderUsers()
            
        } catch {
            print("❌ TangleProfileView: Error fixing duplicate users: \(error)")
        }
    }
    
    // Function to delete all placeholder users (users with names like "User (xxxxx)")
    private func cleanupAllPlaceholderUsers() {
        let fetchRequest: NSFetchRequest<User> = User.fetchRequest()
        
        do {
            let allUsers = try viewContext.fetch(fetchRequest)
            var deletedCount = 0
            
            for user in allUsers {
                guard let name = user.name else { continue }
                
                // Check if this is a placeholder user (format: "User (xxxxx)")
                if name.hasPrefix("User (") && name.hasSuffix(")") {
                    print("🗑️ Deleting placeholder user: '\(name)'")
                    
                    // Update any permissions that reference this placeholder user
                    let permissionsFetch: NSFetchRequest<TanglePermission> = TanglePermission.fetchRequest()
                    permissionsFetch.predicate = NSPredicate(format: "grantedBy == %@ OR grantedTo == %@", user, user)
                    
                    let permissions = try viewContext.fetch(permissionsFetch)
                    for permission in permissions {
                        print("🗑️ Deleting permission involving placeholder user: \(permission.id?.uuidString ?? "unknown")")
                        viewContext.delete(permission)
                    }
                    
                    // Delete the placeholder user
                    viewContext.delete(user)
                    deletedCount += 1
                }
            }
            
            if deletedCount > 0 {
                try viewContext.save()
                print("✅ Deleted \(deletedCount) placeholder users and their associated permissions")
                
                // Force UI refresh
                DispatchQueue.main.async {
                    self.refreshTrigger.toggle()
                }
            } else {
                print("✅ No placeholder users found to delete")
            }
            
        } catch {
            print("❌ Error cleaning up placeholder users: \(error)")
        }
    }
    
    // Function to sync all Firebase user names from Firestore
    private func syncAllFirebaseNamesFromFirestore() {
        let fetchRequest: NSFetchRequest<User> = User.fetchRequest()
        
        do {
            let allUsers = try viewContext.fetch(fetchRequest)
            
            for user in allUsers {
                if let firebaseUID = user.appleID, !firebaseUID.isEmpty {
                    print("🔄 Syncing name for user with Firebase UID: \(firebaseUID)")
                    
                    Task {
                        do {
                            let db = Firestore.firestore()
                            let userDoc = try await db.collection("users").document(firebaseUID).getDocument()
                            
                            if userDoc.exists, let userData = userDoc.data(), let firestoreName = userData["name"] as? String {
                                print("🔍 Found Firestore name '\(firestoreName)' for UID '\(firebaseUID)'")
                                
                                await MainActor.run {
                                    let currentName = user.name ?? "nil"
                                    if currentName != firestoreName {
                                        print("🔄 Updating user name from '\(currentName)' to '\(firestoreName)'")
                                        user.name = firestoreName
                                        
                                        do {
                                            try self.viewContext.save()
                                            print("✅ Successfully updated user name to '\(firestoreName)'")
                                            
                                            // Force UI refresh
                                            DispatchQueue.main.async {
                                                self.refreshTrigger.toggle()
                                            }
                                        } catch {
                                            print("❌ Error saving updated user name: \(error)")
                                        }
                                    } else {
                                        print("✅ Name already matches for UID '\(firebaseUID)'")
                                    }
                                }
                            } else {
                                print("⚠️ No name found in Firestore for UID '\(firebaseUID)'")
                            }
                        } catch {
                            print("❌ Error fetching Firestore user for UID '\(firebaseUID)': \(error)")
                        }
                    }
                }
            }
        } catch {
            print("❌ Error fetching users for name sync: \(error)")
        }
    }
    
    // Helper function to update permissions when merging users
    private func updatePermissionsForMergedUser(from placeholder: User, to realUser: User) {
        let fetchRequest: NSFetchRequest<TanglePermission> = TanglePermission.fetchRequest()
        
        do {
            let allPermissions = try viewContext.fetch(fetchRequest)
            
            for permission in allPermissions {
                var updated = false
                
                if permission.grantedBy == placeholder {
                    permission.grantedBy = realUser
                    updated = true
                    print("🔧 Updated permission grantedBy from placeholder to real user")
                }
                
                if permission.grantedTo == placeholder {
                    permission.grantedTo = realUser
                    updated = true
                    print("🔧 Updated permission grantedTo from placeholder to real user")
                }
                
                if updated {
                    print("🔧 Updated permission: \(permission.grantedBy?.name ?? "nil") → \(permission.grantedTo?.name ?? "nil")")
                }
            }
        } catch {
            print("❌ Error updating permissions for merged user: \(error)")
        }
    }
    
    // Debug function to print all users
    private func debugPrintAllUsers() {
        let fetchRequest: NSFetchRequest<User> = User.fetchRequest()
        
        do {
            let allUsers = try viewContext.fetch(fetchRequest)
            print("🔍 TangleProfileView DEBUG: Found \(allUsers.count) users in Core Data:")
            
            for (index, user) in allUsers.enumerated() {
                print("  User \(index): name='\(user.name ?? "nil")', appleID='\(user.appleID ?? "nil")', id='\(user.id?.uuidString ?? "nil")'")
            }
            
            // Also print Firebase auth state
            if let firebaseUser = Auth.auth().currentUser {
                print("🔍 Firebase Current User: UID='\(firebaseUser.uid)', displayName='\(firebaseUser.displayName ?? "nil")'")
            } else {
                print("🔍 No Firebase current user")
            }
        } catch {
            print("❌ TangleProfileView DEBUG: Error fetching users: \(error)")
        }
    }
    
    // Function to sync Firestore name to Core Data for current user
    private func syncFirebaseNameToCoreData() {
        guard let firebaseUser = Auth.auth().currentUser else { 
            print("⚠️ TangleProfileView: Cannot sync - no Firebase user")
            return 
        }
        
        let firebaseUID = firebaseUser.uid
        print("🔍 TangleProfileView: Attempting to sync name for UID '\(firebaseUID)'")
        
        // Fetch name from Firestore since Firebase Auth displayName can be nil
        Task {
            do {
                let db = Firestore.firestore()
                let userDoc = try await db.collection("users").document(firebaseUID).getDocument()
                
                if userDoc.exists, let userData = userDoc.data(), let firestoreName = userData["name"] as? String {
                    print("🔍 TangleProfileView: Found Firestore name '\(firestoreName)'")
                    
                    // Update Core Data on main thread
                    await MainActor.run {
                        self.updateCoreDataUserName(firebaseUID: firebaseUID, newName: firestoreName)
                    }
                } else {
                    print("⚠️ TangleProfileView: No name found in Firestore for UID '\(firebaseUID)'")
                }
            } catch {
                print("❌ TangleProfileView: Error fetching Firestore user: \(error)")
            }
        }
    }
    
    // Helper function to update Core Data user name
    private func updateCoreDataUserName(firebaseUID: String, newName: String) {
        let fetchRequest: NSFetchRequest<User> = User.fetchRequest()
        fetchRequest.predicate = NSPredicate(format: "appleID == %@", firebaseUID)
        
        do {
            let users = try viewContext.fetch(fetchRequest)
            
            if let coreDataUser = users.first {
                let currentName = coreDataUser.name ?? "nil"
                print("🔍 TangleProfileView: Found Core Data user with current name '\(currentName)'")
                
                if currentName != newName {
                    print("🔄 TangleProfileView: Updating Core Data name from '\(currentName)' to '\(newName)'")
                    coreDataUser.name = newName
                    
                    do {
                        try viewContext.save()
                        print("✅ TangleProfileView: Successfully synced Firestore name to Core Data")
                        
                        // Force UI refresh to show updated name
                        DispatchQueue.main.async {
                            self.refreshTrigger.toggle()
                        }
                    } catch {
                        print("❌ Error saving Core Data: \(error)")
                    }
                } else {
                    print("✅ TangleProfileView: Names already match, no sync needed")
                }
            } else {
                print("⚠️ TangleProfileView: No Core Data user found with Firebase UID '\(firebaseUID)'")
            }
        } catch {
            print("❌ TangleProfileView: Error fetching Core Data user: \(error)")
        }
    }
    
    // Sync permissions from Firestore when TangleProfileView opens to detect revoked connections
    private func syncPermissionsForProfileView() async {
        guard let firebaseUID = firebaseAuth.currentUserUID else {
            print("⚠️ TangleProfileView: No Firebase UID available for permission sync")
            return
        }
        
        print("🔄 TangleProfileView: Starting permission sync from Firestore to detect revoked connections...")
        
        do {
            try await firestoreService.syncPermissionsToLocal(for: firebaseUID, context: viewContext)
            
            // After sync completes, trigger UI refresh for TangleProfileView
            await MainActor.run {
                // Toggle refresh trigger to update permissions in UI
                self.refreshTrigger.toggle()
                print("✅ TangleProfileView: Permission sync completed and connections UI updated")
                
                // Notify MessagesView that profile sync completed
                NotificationCenter.default.post(
                    name: NSNotification.Name("TangleProfileViewSyncCompleted"),
                    object: nil
                )
                print("📨 TangleProfileView: Posted sync completion notification to MessagesView")
            }
        } catch {
            print("❌ TangleProfileView: Error syncing permissions from Firestore: \(error)")
        }
    }
    
    init(isOwnTangle: Bool, tangleName: String, showEmptyStates: Bool) {
        self.isOwnTangle = isOwnTangle
        self.tangleName = tangleName
        self.showEmptyStates = showEmptyStates
        
        // Check for selected test user in UserDefaults
        if let testUserIdString = UserDefaults.standard.string(forKey: "currentTestUserId"),
           let testUserId = UUID(uuidString: testUserIdString) {
            
            // Set up user fetch request for test user
            let userFetchRequest = NSFetchRequest<User>(entityName: "User")
            userFetchRequest.sortDescriptors = [NSSortDescriptor(keyPath: \User.createdAt, ascending: true)]
            userFetchRequest.predicate = NSPredicate(format: "id == %@", testUserId as CVarArg)
            _users = FetchRequest(fetchRequest: userFetchRequest)
            
            // Set up permissions fetch request for test user
            let permissionsFetchRequest = NSFetchRequest<TanglePermission>(entityName: "TanglePermission")
            permissionsFetchRequest.sortDescriptors = [NSSortDescriptor(keyPath: \TanglePermission.createdAt, ascending: false)]
            // Initially use empty predicate, update in onAppear
            permissionsFetchRequest.predicate = NSPredicate(value: false)
            _permissionsGranted = FetchRequest(fetchRequest: permissionsFetchRequest)
            
            print("TangleProfileView: Using test user with ID: \(testUserId.uuidString)")
        } else {
            // Default user fetch request
            let userFetchRequest = NSFetchRequest<User>(entityName: "User")
            userFetchRequest.sortDescriptors = [NSSortDescriptor(keyPath: \User.createdAt, ascending: true)]
            userFetchRequest.predicate = NSPredicate(format: "ANY tangle.conversations.isWithOwnTangle == YES")
            _users = FetchRequest(fetchRequest: userFetchRequest)
            
            // Create a fetch request for permissions granted by the current user
            let permissionsFetchRequest = NSFetchRequest<TanglePermission>(entityName: "TanglePermission")
            permissionsFetchRequest.sortDescriptors = [NSSortDescriptor(keyPath: \TanglePermission.createdAt, ascending: false)]
            // Initially use empty predicate, update in onAppear
            permissionsFetchRequest.predicate = NSPredicate(value: false)
            _permissionsGranted = FetchRequest(fetchRequest: permissionsFetchRequest)
        }
    }
    
    // Data structure for grouping bidirectional connections
    struct ConnectionGroup: Identifiable {
        let id = UUID()
        let otherUser: User
        let userId: String
        var outgoingPermission: TanglePermission? // Permission where current user is grantor
        var incomingPermission: TanglePermission?  // Permission where current user is grantee  
        var outgoingDate: Date?
        var incomingDate: Date?
        
        // Computed properties for UI display
        var relationshipType: String {
            let outgoingActive = outgoingPermission?.isActive == true
            let incomingActive = incomingPermission?.isActive == true
            
            if outgoingPermission != nil && incomingPermission != nil {
                if outgoingActive && incomingActive {
                    return "Mutual connection"
                } else if outgoingActive {
                    return "You shared your Tangle (they revoked theirs)"
                } else if incomingActive {
                    return "Shared their Tangle with you (you revoked yours)"
                } else {
                    return "Mutual connection (both revoked)"
                }
            } else if outgoingPermission != nil {
                return outgoingActive ? "You shared your Tangle" : "You shared your Tangle (revoked)"
            } else if incomingPermission != nil {
                return incomingActive ? "Shared their Tangle with you" : "Shared their Tangle with you (revoked)"
            } else {
                return "Unknown relationship"
            }
        }
        
        var relationshipBadge: String {
            if outgoingPermission != nil && incomingPermission != nil {
                return "↔️"
            } else if outgoingPermission != nil {
                return "→"
            } else if incomingPermission != nil {
                return "←"
            } else {
                return "?"
            }
        }
        
        var isActive: Bool {
            return (outgoingPermission?.isActive == true) || (incomingPermission?.isActive == true)
        }
        
        var mostRecentDate: Date {
            return max(incomingDate ?? Date.distantPast, outgoingDate ?? Date.distantPast)
        }
    }
    
    // Sample data structures for the profile sections
    struct Reflection: Identifiable, Codable {
        var id = UUID() // Changed from let to var for Codable
        let content: String
        let date: Date
    }
    
    struct Theme: Identifiable, Codable {
        var id = UUID() // Changed from let to var for Codable
        let title: String
        let description: String
    }
    
    // Sample data
    @State private var connections: [TanglePermission] = []
    @State private var reflections: [Reflection] = []
    @State private var themes: [Theme] = []
    
    // Insights generation tracking
    @State private var lastGeneratedEntryCount: Int = 0
    @State private var lastGenerationTimestamp: Date?
    @State private var isGeneratingInsights: Bool = false
    
    // Create an instance of the API service
    @StateObject private var apiService = APIService()
    
    // Parse reflections from API response
    private func parseReflections(from response: String) -> [InsightReflection] {
        let lines = response.components(separatedBy: .newlines)
        var reflections: [InsightReflection] = []
        var currentReflection = ""
        
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            
            // Check if this is a numbered reflection (1., 2., 3.)
            if trimmed.hasPrefix("1.") || trimmed.hasPrefix("2.") || trimmed.hasPrefix("3.") {
                // Save previous reflection if exists
                if !currentReflection.isEmpty {
                    reflections.append(InsightReflection(
                        content: currentReflection.trimmingCharacters(in: .whitespacesAndNewlines),
                        date: Date()
                    ))
                }
                // Start new reflection (remove the number)
                currentReflection = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            } else {
                // Continue current reflection
                if !currentReflection.isEmpty {
                    currentReflection += " " + trimmed
                } else {
                    currentReflection = trimmed
                }
            }
        }
        
        // Don't forget the last reflection
        if !currentReflection.isEmpty {
            reflections.append(InsightReflection(
                content: currentReflection.trimmingCharacters(in: .whitespacesAndNewlines),
                date: Date()
            ))
        }
        
        return reflections
    }
    
    // Parse themes from API response
    private func parseThemes(from response: String) -> [InsightTheme] {
        let lines = response.components(separatedBy: .newlines)
        var themes: [InsightTheme] = []
        var currentTitle = ""
        var currentDescription = ""
        
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            
            // Check if this is a theme header
            if trimmed.hasPrefix("Theme ") && trimmed.contains(":") {
                // Save previous theme if exists
                if !currentTitle.isEmpty && !currentDescription.isEmpty {
                    themes.append(InsightTheme(
                        title: currentTitle,
                        description: currentDescription.trimmingCharacters(in: .whitespacesAndNewlines)
                    ))
                }
                // Extract new title (everything after the colon)
                if let colonIndex = trimmed.firstIndex(of: ":") {
                    currentTitle = String(trimmed[trimmed.index(after: colonIndex)...]).trimmingCharacters(in: .whitespaces)
                    currentDescription = ""
                }
            } else {
                // This is part of the description
                if !currentDescription.isEmpty {
                    currentDescription += " " + trimmed
                } else {
                    currentDescription = trimmed
                }
            }
        }
        
        // Don't forget the last theme
        if !currentTitle.isEmpty && !currentDescription.isEmpty {
            themes.append(InsightTheme(
                title: currentTitle,
                description: currentDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            ))
        }
        
        return themes
    }
    
    // Call the insights API directly
    private func callInsightsAPI(type: String, userName: String) async throws -> [[String: Any]] {
        // Get authenticated user
        guard let currentUser = Auth.auth().currentUser else {
            throw NSError(domain: "APIError", code: 401, userInfo: [NSLocalizedDescriptionKey: "User not authenticated"])
        }
        
        // Get fresh auth token
        let idToken = try await currentUser.getIDToken(forcingRefresh: true)
        
        // Prepare request
        guard let url = URL(string: "https://vercel-qc59s6we6-miles-projects-c2a3bc13.vercel.app/api/insights") else {
            throw NSError(domain: "APIError", code: 400, userInfo: [NSLocalizedDescriptionKey: "Invalid URL"])
        }
        
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(idToken)", forHTTPHeaderField: "Authorization")
        
        let requestData: [String: Any] = [
            "type": type,
            "userName": userName
        ]
        
        request.httpBody = try JSONSerialization.data(withJSONObject: requestData)
        
        // Make request
        let (data, response) = try await URLSession.shared.data(for: request)
        
        guard let httpResponse = response as? HTTPURLResponse else {
            throw NSError(domain: "APIError", code: 500, userInfo: [NSLocalizedDescriptionKey: "Invalid response"])
        }
        
        guard httpResponse.statusCode == 200 else {
            if let errorMessage = String(data: data, encoding: .utf8) {
                print("API Error: \(errorMessage)")
            }
            throw NSError(domain: "APIError", code: httpResponse.statusCode, userInfo: [NSLocalizedDescriptionKey: "Request failed with status \(httpResponse.statusCode)"])
        }
        
        // Parse response
        guard let result = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let responseData = result["data"] as? [[String: Any]] else {
            throw NSError(domain: "APIError", code: 422, userInfo: [NSLocalizedDescriptionKey: "Invalid response format"])
        }
        
        return responseData
    }
    
    // Parse reflections from insights API response
    private func parseInsightsReflections(from data: [[String: Any]]) -> [Reflection] {
        return data.compactMap { item in
            guard let content = item["content"] as? String else { return nil }
            
            let date: Date
            if let dateString = item["date"] as? String {
                let formatter = ISO8601DateFormatter()
                date = formatter.date(from: dateString) ?? Date()
            } else {
                date = Date()
            }
            
            return Reflection(content: content, date: date)
        }
    }
    
    // Parse themes from insights API response  
    private func parseInsightsThemes(from data: [[String: Any]]) -> [Theme] {
        return data.compactMap { item in
            guard let title = item["title"] as? String,
                  let description = item["description"] as? String else { return nil }
            
            return Theme(title: title, description: description)
        }
    }

    // Generate insights if needed
    private func generateInsightsIfNeeded() async {
        // Skip for other users' tangles
        if !isOwnTangle {
            return
        }
        
        // Get the current user and their journal entries
        guard let currentUser = currentUser else {
            return
        }
        
        // Always try to load saved insights first
        loadSavedInsights()
        print("Loaded insights from UserDefaults: reflections=\(reflections.count), themes=\(themes.count)")
        
        // Calculate current entry count
        let currentEntryCount = journalEntryCount
        print("Current journal entry count: \(currentEntryCount), last generation count: \(lastGeneratedEntryCount)")
        
        // Check if we need to generate new insights
        if !shouldRegenerateInsights(currentEntryCount: currentEntryCount) {
            // If not, we've already loaded saved insights
            return
        }
        
        // If no journal entries, just use empty state
        if currentEntryCount == 0 {
            reflections = []
            themes = []
            return
        }
        
        // Set generating state
        await MainActor.run {
            isGeneratingInsights = true
        }
        
        do {
            // Fetch journal entries
            let fetchRequest: NSFetchRequest<JournalEntry> = JournalEntry.fetchRequest()
            fetchRequest.predicate = NSPredicate(format: "user == %@", currentUser)
            // let journalEntries = try viewContext.fetch(fetchRequest)
            
            // Generate reflections using the new insights API
            let reflectionData = try await callInsightsAPI(type: "reflections", userName: currentUser.name ?? "User")
            let generatedReflections = parseInsightsReflections(from: reflectionData)
            
            // Generate themes using the new insights API
            let themeData = try await callInsightsAPI(type: "themes", userName: currentUser.name ?? "User")
            let generatedThemes = parseInsightsThemes(from: themeData)
            
            // Update the UI
            await MainActor.run {
                // Update reflections and themes directly
                self.reflections = generatedReflections
                self.themes = generatedThemes
                
                // Update tracking data
                self.lastGeneratedEntryCount = currentEntryCount
                self.lastGenerationTimestamp = Date()
                
                // Save to UserDefaults
                saveInsights()
                isGeneratingInsights = false
            }
        } catch {
            print("Error generating insights: \(error)")
            
            // Reset generating state in case of error
            await MainActor.run {
                isGeneratingInsights = false
                
                // Load any saved insights as fallback
                loadSavedInsights()
            }
        }
    }
    
    // Converted sample connections data to TanglePermission entities
    private func createSamplePermissions() {
        // Temporarily disable sample data creation to avoid confusion with real user
        let enableSampleData = false
        
        // Only proceed if we're showing sample data and the user has a tangle
        if enableSampleData && showEmptyStates == false, 
           let currentUser = users.first, 
           let tangle = currentUser.tangle,
           currentUser.name != "Muyi Xiao" { // Skip if already a sample user
        
            // Check if we already have permissions
            let permissionCheck = permissionsGranted.count
            if permissionCheck > 0 {
                return // Already have permissions, don't create duplicates
            }
            
            // Ensure current user has a proper name first
            if currentUser.name == nil || currentUser.name == "User" {
                currentUser.name = "Your Name"
                try? viewContext.save()
            }
            
            // Create sample users and permissions if needed
            let sampleUserNames = ["Muyi Xiao", "Cory Bernard", "Robert Finch", "Abel Gaines"]
            
            for (index, name) in sampleUserNames.enumerated() {
                // Create a sample grantedTo user
                let grantedToUser = User(context: viewContext)
                grantedToUser.id = UUID()
                grantedToUser.name = name
                grantedToUser.createdAt = Date().addingTimeInterval(-86400 * Double(30 - index * 5))
                grantedToUser.status = "active" // Sample users are active
                
                // Create their Tangle
                let userTangle = Tangle(context: viewContext)
                userTangle.id = UUID()
                userTangle.lastUpdated = Date()
                userTangle.user = grantedToUser
                grantedToUser.tangle = userTangle
                
                // Create permission
                let permission = TanglePermission(context: viewContext)
                permission.id = UUID()
                permission.createdAt = Date().addingTimeInterval(-86400 * Double(30 - index * 7))
                permission.grantedBy = currentUser
                permission.grantedTo = grantedToUser
                permission.tangle = tangle
                
                // First three have access, last one doesn't
                // Just for sample data variety
            }
            
            // Save all sample data
            do {
                try viewContext.save()
                print("Created sample users and permissions")
            } catch {
                print("Error creating sample permissions: \(error)")
            }
        }
    }
    
    // Sample reflections data
    private var sampleReflections: [Reflection] = [
        Reflection(
            content: "Your writing shows a pattern of deeply valuing authenticity in relationships, but you often question whether you're being fully authentic yourself. There's a recurring tension between your desire to be understood and your fear of being truly seen.",
            date: Date().addingTimeInterval(-86400 * 2)
        ),
        Reflection(
            content: "You've been exploring the boundary between solitude and loneliness lately. Your entries suggest you're becoming more comfortable with being alone without feeling isolated, finding creative energy in those quiet moments.",
            date: Date().addingTimeInterval(-86400 * 5)
        ),
        Reflection(
            content: "There's a consistent thread of curiosity about how environments shape thinking. You often describe physical spaces in detail when they impact your emotional state, suggesting a strong connection between place and perspective in your experience.",
            date: Date().addingTimeInterval(-86400 * 9)
        )
    ]
    
    // Sample themes data
    private var sampleThemes: [Theme] = [
        Theme(
            title: "Tension between independence and intimacy",
            description: "Your writing reveals a recurring negotiation between your need for deep connection and your equally strong desire for autonomy. This shows up particularly in how you describe both the excitement and anxiety you feel at the beginning of new relationships."
        ),
        Theme(
            title: "Fascination with thresholds and transitions",
            description: "You often return to the language of boundaries, edges, and in-between spaces. From career shifts to moving homes, you seem to find meaning in these transitional periods perhaps more than in periods of stability."
        )
    ]
    
    // Current user or nil
    private var currentUser: User? {
        // First try to find a user with journal entries
        let userWithEntries = users.first { user in
            return (user.journalEntries?.count ?? 0) > 0
        }
        
        // If found, use that user (most likely the main user)
        if let userWithEntries = userWithEntries {
            return userWithEntries
        }
        
        // Otherwise use the standard isOwnTangle filter
        return isOwnTangle ? users.first : nil
    }
    
    // Get journal entry count from CoreData
    private var journalEntryCount: Int {
        return currentUser?.journalEntries?.count ?? 0
    }
    
    // Notes for other users' tangles and search functionality
    @State private var personalNotes: String = ""
    @State private var isLoadingNote: Bool = false
    @State private var saveWorkItem: DispatchWorkItem?
    @State private var saveStatus: SaveStatus = .idle
    @State private var searchText: String = ""
    @State private var isSearching: Bool = false
    @FocusState private var isNotesFieldFocused: Bool
    
    enum SaveStatus {
        case idle
        case saving
        case saved
        case error
    }
    
    // Invite functionality
    @State private var showingInviteSheet: Bool = false
    @State private var inviteCode: String = ""
    @State private var showingInviteSuccess: Bool = false
    @State private var isGeneratingInvite: Bool = false
    
    // Helper to get the tangle owner's Firebase UID
    private var tangleOwnerUID: String? {
        guard !isOwnTangle else { return nil }
        
        // Find the user whose tangle this is based on the tangleName
        let fetchRequest: NSFetchRequest<User> = User.fetchRequest()
        fetchRequest.predicate = NSPredicate(format: "name == %@", tangleName)
        fetchRequest.fetchLimit = 1
        
        do {
            let users = try viewContext.fetch(fetchRequest)
            let user = users.first { user in
                user.appleID != nil && !user.appleID!.isEmpty
            } ?? users.first
            
            return user?.appleID
        } catch {
            print("❌ Error finding tangle owner: \(error)")
            return nil
        }
    }
    
    // Helper to get the tangle owner's journal entry count
    @State private var tangleOwnerEntryCount: Int = 0
    
    private func loadTangleOwnerEntryCount() async {
        guard !isOwnTangle else { return }
        
        print("📊 DEBUG: Looking for journal entries for tangle owner: \(tangleName)")
        
        // Find the user whose tangle this is based on the tangleName
        let fetchRequest: NSFetchRequest<User> = User.fetchRequest()
        fetchRequest.predicate = NSPredicate(format: "name == %@", tangleName)
        fetchRequest.fetchLimit = 1
        
        do {
            let users = try viewContext.fetch(fetchRequest)
            print("📊 DEBUG: Found \(users.count) users with name '\(tangleName)'")
            
            let user = users.first { user in
                user.appleID != nil && !user.appleID!.isEmpty
            } ?? users.first
            
            guard let user = user, let firebaseUID = user.appleID else {
                print("📊 DEBUG: No user found with Firebase UID for '\(tangleName)'")
                await MainActor.run {
                    self.tangleOwnerEntryCount = 0
                }
                return
            }
            
            print("📊 DEBUG: Found user \(user.name ?? "Unknown") with Firebase UID: \(firebaseUID)")
            print("📊 DEBUG: Core Data shows \(user.journalEntries?.count ?? 0) entries, fetching from Firestore...")
            
            // Fetch the count directly from Firestore
            let firestoreEntries = try await firestoreService.fetchJournalEntries(for: firebaseUID)
            let count = firestoreEntries.count
            
            print("📊 DEBUG: Firestore shows \(count) journal entries for \(user.name ?? "Unknown")")
            
            await MainActor.run {
                self.tangleOwnerEntryCount = count
            }
            
        } catch {
            print("❌ Error finding tangle owner for entry count: \(error)")
            await MainActor.run {
                self.tangleOwnerEntryCount = 0
            }
        }
    }
    
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                headerView
                profileInfoView
                
                if isOwnTangle {
                    // For user's own tangle
                    reflectionsSection
                    themesSection
                    connectionManagementSection
                } else {
                    // For other users' tangles
                    personalNotesSection
                }
                
                Spacer(minLength: 40)
            }
        }
        .background(Color(red: 0.98, green: 0.97, blue: 0.96))
        .colorScheme(.light) // Force light mode regardless of system setting
        .onAppear {
            // Update permissions fetch request
            if let currentUser = currentUser {
                // Force a fresh fetch of permissions by first clearing the predicate
                permissionsGranted.nsPredicate = NSPredicate(value: false)
                
                // Then after a brief delay, set the correct predicate
                DispatchQueue.main.async {
                    // Show ALL permissions involving the current user (both granted and received)
                    self.permissionsGranted.nsPredicate = NSPredicate(format: "grantedBy == %@ OR grantedTo == %@", currentUser, currentUser)
                    print("TangleProfileView: Updated permissions predicate for user: \(currentUser.name ?? "Unknown")")
                    print("TangleProfileView: Current permissions count: \(self.permissionsGranted.count)")
                    
                    // Toggle refresh trigger to ensure UI updates
                    self.refreshTrigger.toggle()
                }
                
                // Load or create sample connections if needed
            if !showEmptyStates {
                    if permissionsGranted.isEmpty {
                        createSamplePermissions()
                    }
                    }
                    
                    print("TangleProfileView appeared - will check if insights need regeneration")
                    
                    // Sync permissions from Firestore to detect any revoked connections
                    Task {
                        await syncPermissionsForProfileView()
                    }
                    
                    // Sync Firebase displayName to Core Data for consistency
                    syncFirebaseNameToCoreData()
                    
                    // Debug: Print all users to understand the state
                    debugPrintAllUsers()
                    
                    // Fix duplicate users issue
                    fixDuplicateUsers()
                    
                // Always start insight generation process (not dependent on showEmptyStates)
                    Task {
                        await generateInsightsIfNeeded()
                }
                
                // Load personal note and entry count for shared tangles
                if !isOwnTangle {
                    Task {
                        await loadPersonalNote()
                        await loadTangleOwnerEntryCount()
                    }
                }
            }
            
            // Register for notifications about sharing changes
            NotificationCenter.default.addObserver(
                forName: NSNotification.Name("TangleSharingCompleted"),
                object: nil,
                queue: .main
            ) { [self] _ in
                print("TangleProfileView received sharing update notification")
                if let currentUser = self.currentUser {
                    // Refresh permissions list using the same technique - first clear, then set
                    self.permissionsGranted.nsPredicate = NSPredicate(value: false)
                    
                    // Wait a brief moment before setting the proper predicate
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                        // Show ALL permissions involving the current user (both granted and received)
                        self.permissionsGranted.nsPredicate = NSPredicate(format: "grantedBy == %@ OR grantedTo == %@", currentUser, currentUser)
                        print("TangleProfileView: Updated permissions after sharing, count: \(self.permissionsGranted.count)")
                        
                        // Toggle refresh trigger to ensure UI updates
                        self.refreshTrigger.toggle()
                    }
                }
            }
        }
        .onDisappear {
            print("TangleProfileView disappeared")
            // Remove observers
            NotificationCenter.default.removeObserver(
                self,
                name: NSNotification.Name("TangleSharingCompleted"),
                object: nil
            )
        }
        .onChange(of: refreshTrigger) { _, _ in
            print("🔄 Refresh trigger fired - updating UI")
            // Reduced Core Data refreshing - only refresh when absolutely necessary
            // viewContext.refreshAllObjects() // Commented out to reduce excessive refreshing
            
            // Check permissions after a brief delay to allow Core Data to settle
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                print("🔄 Checking permissions after refresh...")
                if permissionsGranted.isEmpty {
                    print("🚨 @FetchRequest still empty after refresh - trying manual reset")
                    // Try to force a view refresh by updating the predicate again
                    if let currentUser = users.first {
                        let predicate = NSPredicate(format: "grantedTo == %@ OR grantedBy == %@", currentUser, currentUser)
                        permissionsGranted.nsPredicate = predicate
                        print("🔄 Manually reset predicate")
                    }
                } else {
                    print("✅ @FetchRequest now has \(permissionsGranted.count) permissions")
                }
            }
        }
        .sheet(isPresented: $showSettings) {
            SettingsView()
        }
        .sheet(isPresented: $showingAddConnectionSheet) {
            AddConnectionView()
        }
        .sheet(isPresented: $showingInviteSheet) {
            InviteSheetView(isPresented: $showingInviteSheet, inviteCode: $inviteCode, showingInviteSuccess: $showingInviteSuccess)
        }
    }
    
    private var headerView: some View {
        HStack {
            Button(action: { dismiss() }) {
                Image(systemName: "chevron.left")
                    .font(.title3)
                    .foregroundColor(.blue)
            }
            
            Spacer()
            
            Text(isOwnTangle ? "My Tangle" : "\(tangleName)'s Tangle")
                .font(.headline)
                .fontWeight(.medium)
            
            Spacer()
            
            if isOwnTangle {
                Button(action: {
                    // Show settings
                    showSettings = true
                }) {
                    Image(systemName: "gear")
                        .font(.title3)
                        .foregroundColor(.blue)
                }
            }
        }
        .padding()
    }
    
    private var profileInfoView: some View {
        HStack(spacing: 16) {
            Image(isOwnTangle ? "tangle" : "tangle_1")
                .resizable()
                .scaledToFit()
                .frame(width: 80, height: 80)
            
            VStack(alignment: .leading, spacing: 4) {
                if isOwnTangle {
                    Text(firebaseDisplayName)
                    .font(.title2)
                    .fontWeight(.bold)
                
                    let entryCount = currentUser?.journalEntries?.count ?? 0
                    Text("Based on \(entryCount) journal \(entryCount == 1 ? "entry" : "entries")")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    
                    // Debug info
                    #if DEBUG
                    if let userId = currentUser?.id?.uuidString {
                        Text("User ID: \(String(userId.prefix(8)))")
                            .font(.caption2)
                            .foregroundColor(.gray.opacity(0.6))
                    }
                    #endif
                } else {
                    Text(tangleName)
                        .font(.title2)
                        .fontWeight(.bold)
                    
                    let entryCount = tangleOwnerEntryCount
                    Text("Based on \(entryCount) journal \(entryCount == 1 ? "entry" : "entries")")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
            }
        }
        .padding(.horizontal)
    }
    
    private var reflectionsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
            SectionHeader(
                title: "Recent Reflections", 
                date: lastGenerationTimestamp
            )
                
                Spacer()
                
                // Manual refresh button for testing
                Button(action: {
                    Task {
                        await forceRegenerateInsights()
                    }
                }) {
                    Image(systemName: "arrow.clockwise")
                        .font(.title3)
                        .foregroundColor(.blue)
                }
                .disabled(isGeneratingInsights)
                .padding(.trailing)
            }
            
            if isGeneratingInsights {
                VStack(spacing: 16) {
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle())
                    
                    Text("Generating reflections...")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
            } else if reflections.isEmpty {
                emptyStateView(
                    icon: "brain.head.profile",
                    title: "No reflections yet",
                    message: "As you write more journal entries, your Tangle will generate insights based on your writing patterns"
                )
            } else {
                ForEach(reflections) { reflection in
                    reflectionCard(for: reflection)
                }
            }
        }
    }
    
    private func reflectionCard(for reflection: Reflection) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(reflection.content)
                .font(.body)
                .lineSpacing(4) // Add a bit more space between lines for readability
        }
        .padding(.horizontal)
        .padding(.bottom, 16) // More space between reflections
    }
    
    private var themesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
            SectionHeader(
                title: "Emerging Themes",
                date: lastGenerationTimestamp
            )
                
                Spacer()
                
                // Manual refresh button for testing
                Button(action: {
                    Task {
                        await forceRegenerateInsights()
                    }
                }) {
                    Image(systemName: "arrow.clockwise")
                        .font(.title3)
                        .foregroundColor(.blue)
                }
                .disabled(isGeneratingInsights)
                .padding(.trailing)
            }
            
            if isGeneratingInsights {
                VStack(spacing: 16) {
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle())
                    
                    Text("Identifying themes...")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
            } else if themes.isEmpty {
                emptyStateView(
                    icon: "square.stack.3d.up",
                    title: "No themes identified yet",
                    message: "As you continue journaling, your Tangle will identify recurring themes and patterns in your writing"
                )
            } else {
                ForEach(themes) { theme in
                    themeCard(for: theme)
                }
            }
        }
    }
    
    private func themeCard(for theme: Theme) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(theme.title)
                .font(.headline)
                .fontWeight(.medium)
            
            Text(theme.description)
                .font(.body)
                .lineSpacing(4)
        }
        .padding(.horizontal)
        .padding(.bottom, 20) // Add more space between themes
    }
    
    private var connectionManagementSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Custom header with search button
            HStack {
                Text("Manage Connections")
                    .font(.title3)
                    .fontWeight(.bold)
                
                Spacer()
                
                Button(action: {
                    withAnimation(.spring()) {
                        isSearching.toggle()
                        if !isSearching {
                            // Clear search when closing
                            searchText = ""
                        }
                    }
                }) {
                    Image(systemName: isSearching ? "xmark.circle.fill" : "magnifyingglass")
                        .font(.title3)
                        .foregroundColor(.blue)
                }
            }
            .padding(.horizontal)
            .padding(.top, 8)
            
            Divider()
                .padding(.horizontal)
            
            // Invite Friends Section
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Image(systemName: "link")
                        .foregroundColor(.blue)
                        .font(.title3)
                    
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Invite Friends")
                            .font(.headline)
                            .fontWeight(.semibold)
                        
                        Text("Share your Tangle with a simple link")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    
                    Spacer()
                    
                    Button(action: {
                        generateInviteToken()
                    }) {
                        HStack {
                            Text("Share Link")
                            .font(.subheadline.weight(.medium))
                        }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .background(Color.blue)
                            .foregroundColor(.white)
                            .cornerRadius(20)
                    }
                    .disabled(isGeneratingInvite) // Keep disabled state for functionality
                }
                .padding()
                .background(Color.white)
                .cornerRadius(12)
                .shadow(color: Color.black.opacity(0.1), radius: 4, x: 0, y: 2)
            }
            .padding(.horizontal)
            
            // Search bar - only visible when searching
            if isSearching {
                HStack {
                    Image(systemName: "magnifyingglass")
                        .foregroundColor(.gray)
                    
                    TextField("Search connections", text: $searchText)
                        .font(.system(size: 17))
                    
                    if !searchText.isEmpty {
                        Button(action: {
                            searchText = ""
                        }) {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundColor(.gray)
                        }
                    }
                }
                .padding(10)
                .background(Color.gray.opacity(0.1))
                .cornerRadius(10)
                .padding(.horizontal)
                .padding(.bottom, 4)
                .transition(.opacity)
            }
            
            // Grouped connections to avoid duplicates for bidirectional relationships
            VStack(spacing: 0) {
                ForEach(groupedConnections) { connectionGroup in
                    connectionGroupCard(for: connectionGroup)
                }
            }
            .padding(.vertical, 4)
            
            // Empty state when no search results
            if !searchText.isEmpty && groupedConnections.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "person.slash")
                        .font(.largeTitle)
                        .foregroundColor(.gray)
                    
                    Text("No matches found")
                        .font(.headline)
                        .foregroundColor(.gray)
                    
                    Text("Try a different search term")
                        .font(.subheadline)
                        .foregroundColor(.gray)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
            }
            
            // Empty state when no connections at all
            if searchText.isEmpty && permissionsGranted.isEmpty {
                emptyStateView(
                    icon: "person.badge.plus",
                    title: "No connections yet",
                    message: "Share your Tangle with friends or connect to others' Tangles to start building your network"
                )
            }
        }
    }
    
        // Group permissions by user to avoid duplicate entries for bidirectional connections
    private var groupedConnections: [ConnectionGroup] {
        print("🔍 DEBUG groupedConnections: Total permissions: \(permissionsGranted.count)")
        
        let allPermissions = Array(permissionsGranted) // Now includes both active and inactive
        
        // Group permissions by the other user (person we're connected to)
        var groups: [String: ConnectionGroup] = [:]
        
        for permission in allPermissions {
            let (otherUser, _) = getOtherUserAndRelationship(for: permission)
            
            guard let otherUser = otherUser,
                  let userId = otherUser.id?.uuidString else { continue }
            
            // Create or update the group for this user
            if var existingGroup = groups[userId] {
                // Add this permission to the existing group
                if permission.grantedBy == currentUser {
                    existingGroup.outgoingPermission = permission
                    existingGroup.outgoingDate = permission.createdAt
                } else {
                    existingGroup.incomingPermission = permission
                    existingGroup.incomingDate = permission.createdAt
                }
                groups[userId] = existingGroup
            } else {
                // Create new group for this user
                var newGroup = ConnectionGroup(
                    otherUser: otherUser,
                    userId: userId
                )
        
                if permission.grantedBy == currentUser {
                    newGroup.outgoingPermission = permission
                    newGroup.outgoingDate = permission.createdAt
                } else {
                    newGroup.incomingPermission = permission
                    newGroup.incomingDate = permission.createdAt
                }
                
                groups[userId] = newGroup
            }
        }
        
        let result = Array(groups.values).sorted { group1, group2 in
            // Sort by active status first (active connections at top), then by date
            let group1HasActive = (group1.outgoingPermission?.isActive == true) || (group1.incomingPermission?.isActive == true)
            let group2HasActive = (group2.outgoingPermission?.isActive == true) || (group2.incomingPermission?.isActive == true)
            
            if group1HasActive != group2HasActive {
                return group1HasActive // Active connections first
            }
            
            // If both have same active status, sort by date
            let date1 = max(group1.incomingDate ?? Date.distantPast, group1.outgoingDate ?? Date.distantPast)
            let date2 = max(group2.incomingDate ?? Date.distantPast, group2.outgoingDate ?? Date.distantPast)
            return date1 > date2
        }
        
        // Apply search filter
        if searchText.isEmpty {
            return result
        } else {
            return result.filter { group in
                group.otherUser.name?.lowercased().contains(searchText.lowercased()) ?? false
            }
        }
    }
    
    // New card for grouped connections (handles bidirectional relationships elegantly)
    private func connectionGroupCard(for connectionGroup: ConnectionGroup) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                // Avatar - use the same tangle image as in Messages view
                Image(getTangleImageForUser(connectionGroup.otherUser.name ?? ""))
                    .resizable()
                    .scaledToFit()
                    .frame(width: 44, height: 44)
                    .padding(.trailing, -2) // Compensate for PNG whitespace
                    .opacity(connectionGroup.isActive ? 1.0 : 0.5) // Dim inactive avatars

                // User info
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(connectionGroup.otherUser.name ?? "Unknown")
                            .font(.headline)
                            .fontWeight(.medium)
                            .foregroundColor(connectionGroup.isActive ? .primary : .gray)
                        
                        if !connectionGroup.isActive {
                            Text("(Revoked)")
                                .font(.caption)
                                .foregroundColor(.red)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.red.opacity(0.1))
                                .cornerRadius(4)
                        }
                    }
                    
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Connected \(formatDateRelative(connectionGroup.mostRecentDate))")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .opacity(connectionGroup.isActive ? 1.0 : 0.7)
                        
                        // Show relationship type
                        Text(connectionGroup.relationshipType)
                            .font(.caption)
                            .foregroundColor(connectionGroup.isActive ? .blue : .gray)
                    }
                }
                
                Spacer()
                
                // Delete button (or menu for bidirectional)
                if connectionGroup.outgoingPermission != nil && connectionGroup.incomingPermission != nil {
                    // Bidirectional - show menu with options
                    Menu {
                        if let outgoingPermission = connectionGroup.outgoingPermission {
                            Button("Remove your share", role: .destructive) {
                                deletePermission(outgoingPermission)
                            }
                        }
                        
                        if let incomingPermission = connectionGroup.incomingPermission {
                            Button("Remove their share", role: .destructive) {
                                deletePermission(incomingPermission)
                            }
                        }
                        
                        Button("Remove both", role: .destructive) {
                            if let outgoing = connectionGroup.outgoingPermission {
                                deletePermission(outgoing)
                            }
                            if let incoming = connectionGroup.incomingPermission {
                                deletePermission(incoming)
                            }
                        }
                    } label: {
                        VStack(alignment: .center, spacing: 4) {
                            Image(systemName: "ellipsis")
                                .foregroundColor(.red)
                            
                            Text("Manage")
                                .font(.caption)
                                .foregroundColor(.red)
                        }
                        .frame(width: 60)
                    }
                } else {
                    // Unidirectional - show appropriate button based on permission status
                    if let outgoingPermission = connectionGroup.outgoingPermission {
                        // Current user granted permission
                        if outgoingPermission.isActive {
                            // Active permission - they can revoke it
                            Button(action: {
                                deletePermission(outgoingPermission)
                            }) {
                                VStack(alignment: .center, spacing: 4) {
                                    Image(systemName: "trash")
                                        .foregroundColor(.red)
                                    
                                    Text("Remove")
                                        .font(.caption)
                                        .foregroundColor(.red)
                                }
                                .frame(width: 60)
                            }
                        } else {
                            // Already revoked - show revoked indicator
                            VStack(alignment: .center, spacing: 4) {
                                Image(systemName: "xmark.circle")
                                    .foregroundColor(.gray)
                                
                                Text("Revoked")
                                    .font(.caption)
                                    .foregroundColor(.gray)
                            }
                            .frame(width: 60)
                        }
                    } else {
                        // Current user is the receiver - they cannot remove the permission
                        VStack(alignment: .center, spacing: 4) {
                            Image(systemName: "lock")
                                .foregroundColor(.gray)
                            
                            Text("Received")
                                .font(.caption)
                                .foregroundColor(.gray)
                        }
                        .frame(width: 60)
                    }
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 10)
            .opacity(connectionGroup.isActive ? 1.0 : 0.8) // Slightly dim the entire card for inactive connections
            
            Divider()
        }
    }

    // Helper function to delete a permission
    private func deletePermission(_ permission: TanglePermission) {
        let (otherUser, relationshipType) = getOtherUserAndRelationship(for: permission)
        if let userName = otherUser?.name {
            print("Revoking connection with \(userName) (\(relationshipType))")
            
            // Get permission data before updating
            let permissionId = permission.id?.uuidString ?? ""
            let grantedByFirebaseUID = permission.grantedBy?.appleID ?? ""
            let grantedToFirebaseUID = permission.grantedTo?.appleID ?? ""
            
            // Clean up associated data before revoking permission
            cleanupAssociatedData(for: permission)
            
            // SOFT DELETE: Set isActive = false instead of deleting the permission
            if let grantedBy = permission.grantedBy, let grantedTo = permission.grantedTo {
                let allPermissionsRequest: NSFetchRequest<TanglePermission> = TanglePermission.fetchRequest()
                allPermissionsRequest.predicate = NSPredicate(format: "grantedBy == %@ AND grantedTo == %@", grantedBy, grantedTo)
                
                do {
                    let allPermissions = try viewContext.fetch(allPermissionsRequest)
                    print("🔄 Found \(allPermissions.count) permissions to revoke between these users")
                    
                    for permissionToRevoke in allPermissions {
                        permissionToRevoke.isActive = false
                        print("✅ Set permission \(permissionToRevoke.id?.uuidString ?? "unknown") to inactive")
                    }
                } catch {
                    print("❌ Error finding all permissions to revoke: \(error)")
                    // Fallback to revoking just the one permission
                    permission.isActive = false
                }
            } else {
                // Fallback to revoking just the one permission
                permission.isActive = false
            }
            
            // Save changes
            do {
                try viewContext.save()
                
                // Post notification to refresh all UI components
                NotificationCenter.default.post(
                    name: NSNotification.Name("TanglePermissionDeleted"),
                    object: nil
                )
                
                // If CoreData update succeeds, also update Firestore
                if !permissionId.isEmpty && !grantedByFirebaseUID.isEmpty && !grantedToFirebaseUID.isEmpty {
                    Task {
                        do {
                            try await firestoreService.deleteTanglePermission(
                                permissionId: permissionId,
                                grantedByFirebaseUID: grantedByFirebaseUID,
                                grantedToFirebaseUID: grantedToFirebaseUID
                            )
                            print("Successfully revoked tangle permission in Firestore")
                        } catch {
                            print("Error revoking tangle permission in Firestore: \(error)")
                            // Note: We don't revert the CoreData change even if Firestore fails
                            // This prevents the app from getting stuck with unsynced data
                        }
                    }
                }
                
                // Force UI refresh with updated predicate
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    // This will trigger a UI refresh by fetching updated permissions
                    if let currentUser = self.currentUser {
                        permissionsGranted.nsPredicate = NSPredicate(format: "grantedBy == %@ OR grantedTo == %@", currentUser, currentUser)
                    }
                }
            } catch {
                print("Error revoking permission in CoreData: \(error)")
            }
        }
    }
    
    // Helper function to clean up data associated with a permission
    private func cleanupAssociatedData(for permission: TanglePermission) {
        // DO NOT DELETE conversations when permissions are revoked
        // This preserves chat history for when permissions are re-granted
        // The UI will handle showing/hiding chats based on permission status
        
        print("🧹 Permission revoked - preserving conversation history for potential re-grant")
        
        // We could optionally mark conversations as "inactive" if needed for UI,
        // but we don't delete them to avoid duplicate chats when re-granted
        
        // Check if the other user has any remaining permissions
        // If not, we could optionally clean up their User entity
        // (commented out for now to be conservative)
        /*
        if let otherUser = (permission.grantedBy == currentUser) ? permission.grantedTo : permission.grantedBy {
            let remainingPermissionsRequest: NSFetchRequest<TanglePermission> = TanglePermission.fetchRequest()
            remainingPermissionsRequest.predicate = NSPredicate(format: "grantedBy == %@ OR grantedTo == %@", otherUser, otherUser)
            
            do {
                let remainingPermissions = try viewContext.fetch(remainingPermissionsRequest)
                if remainingPermissions.count <= 1 { // Only the one we're about to delete
                    print("🧹 No remaining permissions for user \(otherUser.name ?? "Unknown"), could clean up user entity")
                    // Optionally delete the user and their tangle here
                }
            } catch {
                print("Error checking remaining permissions: \(error)")
            }
        }
        */
    }

    // Legacy card for permission entity (keeping for backwards compatibility)
    private func permissionCard(for permission: TanglePermission) -> some View {
        // Determine which user to display and the relationship type
        let (otherUser, relationshipType) = getOtherUserAndRelationship(for: permission)
        
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                // Avatar - use the same tangle image as in Messages view
                Image(getTangleImageForUser(otherUser?.name ?? ""))
                    .resizable()
                    .scaledToFit()
                    .frame(width: 44, height: 44)
                    .padding(.trailing, -2) // Compensate for PNG whitespace
                
                // User info
                VStack(alignment: .leading, spacing: 4) {
                    Text(otherUser?.name ?? "Unknown")
                        .font(.headline)
                        .fontWeight(.medium)
                    
                    VStack(alignment: .leading, spacing: 2) {
                        if let date = permission.createdAt {
                            Text("Connected \(formatDateRelative(date))")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        }
                        
                        // Show relationship type
                        Text(relationshipType)
                            .font(.caption)
                            .foregroundColor(.blue)
                    }
                }
                
                Spacer()
                
                // Delete button
                Button(action: {
                    // Revoke the permission when button is pressed (soft delete)
                    let (otherUser, relationshipType) = getOtherUserAndRelationship(for: permission)
                    if let userName = otherUser?.name {
                        print("Revoking connection with \(userName) (\(relationshipType))")
                        
                        // Get permission data before updating
                        let permissionId = permission.id?.uuidString ?? ""
                        let grantedByFirebaseUID = permission.grantedBy?.appleID ?? ""
                        let grantedToFirebaseUID = permission.grantedTo?.appleID ?? ""
                        
                        // SOFT DELETE: Set isActive = false instead of deleting the permission
                        if let grantedBy = permission.grantedBy, let grantedTo = permission.grantedTo {
                            let allPermissionsRequest: NSFetchRequest<TanglePermission> = TanglePermission.fetchRequest()
                            allPermissionsRequest.predicate = NSPredicate(format: "grantedBy == %@ AND grantedTo == %@", grantedBy, grantedTo)
                            
                            do {
                                let allPermissions = try viewContext.fetch(allPermissionsRequest)
                                print("🔄 Found \(allPermissions.count) permissions to revoke between these users")
                                
                                for permissionToRevoke in allPermissions {
                                    permissionToRevoke.isActive = false
                                    print("✅ Set permission \(permissionToRevoke.id?.uuidString ?? "unknown") to inactive")
                                }
                            } catch {
                                print("❌ Error finding all permissions to revoke: \(error)")
                                // Fallback to revoking just the one permission
                                permission.isActive = false
                            }
                        } else {
                            // Fallback to revoking just the one permission
                            permission.isActive = false
                        }
                        
                        // Save changes
                        do {
                            try viewContext.save()
                            
                            // Post notification to refresh all UI components
                            NotificationCenter.default.post(
                                name: NSNotification.Name("TanglePermissionDeleted"),
                                object: nil
                            )
                            
                            // If CoreData update succeeds, also update Firestore
                            if !permissionId.isEmpty && !grantedByFirebaseUID.isEmpty && !grantedToFirebaseUID.isEmpty {
                                Task {
                                    do {
                                        try await firestoreService.deleteTanglePermission(
                                            permissionId: permissionId,
                                            grantedByFirebaseUID: grantedByFirebaseUID,
                                            grantedToFirebaseUID: grantedToFirebaseUID
                                        )
                                        print("Successfully revoked tangle permission in Firestore")
                                    } catch {
                                        print("Error revoking tangle permission in Firestore: \(error)")
                                        // Note: We don't revert the CoreData change even if Firestore fails
                                        // This prevents the app from getting stuck with unsynced data
                                    }
                                }
                            }
                            
                            // Force UI refresh with updated predicate
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                                // This will trigger a UI refresh by fetching updated permissions
                                if let currentUser = self.currentUser {
                                    permissionsGranted.nsPredicate = NSPredicate(format: "grantedBy == %@ OR grantedTo == %@", currentUser, currentUser)
                                }
                            }
                        } catch {
                            print("Error revoking permission in CoreData: \(error)")
                        }
                    }
                }) {
                    VStack(alignment: .center, spacing: 4) {
                        Image(systemName: "trash")
                            .foregroundColor(.red)
                        
                        Text("Remove")
                        .font(.caption)
                            .foregroundColor(.red)
                    }
                    .frame(width: 60) // Set a fixed width for proper centering
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 10)
            
            Divider()
        }
    }
    
    // Helper function to get a consistent tangle image for any user based on their name
    private func getTangleImageForUser(_ userName: String) -> String {
        // Return default tangle for empty names
        guard !userName.isEmpty else { return "tangle" }
        
        // Use hash of the user's name to consistently assign a tangle image
        let hash = abs(userName.hashValue)
        let tangleNumber = (hash % 7) + 1  // Will give us 1-7
        
        return "tangle_\(tangleNumber)"
    }
    
    // Helper function to determine which user to display and the relationship type
    private func getOtherUserAndRelationship(for permission: TanglePermission) -> (User?, String) {
        guard let currentUser = currentUser else {
            print("🔍 DEBUG getOtherUserAndRelationship: No current user")
            return (nil, "Unknown relationship")
        }
        
        print("🔍 DEBUG getOtherUserAndRelationship:")
        print("  - Current user: \(currentUser.name ?? "nil") (ID: \(currentUser.id?.uuidString ?? "nil"))")
        print("  - Permission grantedBy: \(permission.grantedBy?.name ?? "nil") (ID: \(permission.grantedBy?.id?.uuidString ?? "nil"))")
        print("  - Permission grantedTo: \(permission.grantedTo?.name ?? "nil") (ID: \(permission.grantedTo?.id?.uuidString ?? "nil"))")
        
        if permission.grantedBy == currentUser {
            // Current user granted access to someone else
            print("  - Result: Current user is grantor, showing grantedTo")
            return (permission.grantedTo, "You shared your Tangle")
        } else if permission.grantedTo == currentUser {
            // Someone else granted access to current user
            print("  - Result: Current user is grantee, showing grantedBy")
            return (permission.grantedBy, "Shared their Tangle with you")
        } else {
            // This shouldn't happen with our predicate, but handle it gracefully
            print("  - Result: Unknown relationship - current user not involved")
            return (nil, "Unknown relationship")
        }
    }
    
    private func formatDateRelative(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: Date())
    }
    
    private func formatDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        return formatter.string(from: date)
    }
    
    // Helper function for empty states
    private func emptyStateView(icon: String, title: String, message: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: icon)
                .font(.system(size: 48))
                .foregroundColor(.gray)
                .padding(.top, 24)
            
            Text(title)
                .font(.headline)
                .foregroundColor(.gray)
            
            Text(message)
                .font(.subheadline)
                .foregroundColor(.gray)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 280)
                .padding(.bottom, 24)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
    }
    
    // Personal notes section for other people's tangles
    private var personalNotesSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Notes section header
            HStack {
                Text("My Notes")
                    .font(.title3)
                    .fontWeight(.bold)
                
                Spacer()
                
                // Save indicator that appears when editing, loading, or saving
                if isLoadingNote {
                    Text("Loading...")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .transition(.opacity)
                } else {
                    switch saveStatus {
                    case .saving:
                        Text("Saving...")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .transition(.opacity)
                    case .saved:
                        Text("Saved!")
                            .font(.caption)
                            .foregroundColor(.green)
                            .transition(.opacity)
                    case .error:
                        Text("Error saving")
                            .font(.caption)
                            .foregroundColor(.red)
                            .transition(.opacity)
                    case .idle:
                        EmptyView()
                    }
                }
            }
            .padding(.horizontal)
            .padding(.top, 8)
            
            Divider()
                .padding(.horizontal)
            
            Text("Private notes only visible to you")
                .font(.caption)
                .foregroundColor(.secondary)
                .padding(.horizontal)
            
            // Notes text editor with custom appearance for text alignment
            VStack(alignment: .leading, spacing: 0) {
                if personalNotes.isEmpty {
                    // Regular text with proper alignment instead of TextEditor when empty
                    Text("Add your personal notes about this person here...")
                        .foregroundColor(Color.gray.opacity(0.8))
                        .padding(.vertical, 8)
                        .onTapGesture {
                            isNotesFieldFocused = true
                            // Set some temporary text to prevent placeholder from showing
                            if personalNotes.isEmpty {
                                personalNotes = " "
                            }
                        }
                } else {
                    // Only show TextEditor when it has content or is focused
                    TextEditor(text: $personalNotes)
                        .focused($isNotesFieldFocused)
                        .frame(minHeight: 200)
                        .scrollContentBackground(.hidden)
                        .background(Color(red: 0.98, green: 0.97, blue: 0.96))
                        .padding(.vertical, 8)
                        // Remove top/bottom padding but maintain left alignment
                        .padding(.horizontal, -8)
                        .disabled(isLoadingNote)
                        .onChange(of: personalNotes) { _, _ in
                            // Reset save status when user starts typing
                            if saveStatus == .saved || saveStatus == .error {
                                saveStatus = .idle
                            }
                            
                            // Trigger auto-save when text changes
                            if !isLoadingNote {
                                savePersonalNote()
                            }
                        }
                }
            }
            .background(Color(red: 0.98, green: 0.97, blue: 0.96))
            .padding(.horizontal)
        }
    }
    
    // Load insights from UserDefaults
    private func loadSavedInsights() {
        // Get user-specific keys with namespace
        let userId = currentUser?.id?.uuidString ?? "default"
        let reflectionsKey = "tangle_reflections_\(userId)"
        let themesKey = "tangle_themes_\(userId)"
        let countKey = "tangle_last_entry_count_\(userId)"
        let timestampKey = "tangle_last_generation_time_\(userId)"
        
        // Load reflections
        if let reflectionsData = UserDefaults.standard.data(forKey: reflectionsKey),
           let savedReflections = try? JSONDecoder().decode([Reflection].self, from: reflectionsData) {
            self.reflections = savedReflections
        } else {
            // Clear reflections if none found for this user
            self.reflections = []
        }
        
        // Load themes
        if let themesData = UserDefaults.standard.data(forKey: themesKey),
           let savedThemes = try? JSONDecoder().decode([Theme].self, from: themesData) {
            self.themes = savedThemes
        } else {
            // Clear themes if none found for this user
            self.themes = []
        }
        
        // Load metadata
        self.lastGeneratedEntryCount = UserDefaults.standard.integer(forKey: countKey)
        self.lastGenerationTimestamp = UserDefaults.standard.object(forKey: timestampKey) as? Date
        
        print("Loaded insights for user \(userId), reflections: \(reflections.count), themes: \(themes.count)")
    }
    
    // Save insights to UserDefaults
    private func saveInsights() {
        guard !reflections.isEmpty || !themes.isEmpty else { 
            print("No insights to save to UserDefaults")
            return 
        }
        
        // Get user-specific keys with namespace
        let userId = currentUser?.id?.uuidString ?? "default"
        let reflectionsKey = "tangle_reflections_\(userId)"
        let themesKey = "tangle_themes_\(userId)"
        let countKey = "tangle_last_entry_count_\(userId)"
        let timestampKey = "tangle_last_generation_time_\(userId)"
        
        do {
            // Save reflections
            let reflectionsData = try JSONEncoder().encode(reflections)
            UserDefaults.standard.set(reflectionsData, forKey: reflectionsKey)
            
            // Save themes
            let themesData = try JSONEncoder().encode(themes)
            UserDefaults.standard.set(themesData, forKey: themesKey)
            
            // Save metadata
            UserDefaults.standard.set(lastGeneratedEntryCount, forKey: countKey)
            UserDefaults.standard.set(lastGenerationTimestamp, forKey: timestampKey)
            
            print("Saved insights for user \(userId): reflections=\(reflections.count), themes=\(themes.count), entryCount=\(lastGeneratedEntryCount)")
        } catch {
            print("Error saving insights: \(error)")
        }
    }
    
    // Check if insights need regeneration based on content changes
    private func shouldRegenerateInsights(currentEntryCount: Int) -> Bool {
        guard let currentUser = currentUser else {
            print("No current user found - cannot check for insight regeneration")
            return false
        }
        
        // If we've never generated insights, we should generate them
        if lastGenerationTimestamp == nil {
            print("No previous generation timestamp found - will generate insights")
            return true
        }
        
        // Get all journal entries for content analysis
        let fetchRequest: NSFetchRequest<JournalEntry> = JournalEntry.fetchRequest()
        fetchRequest.predicate = NSPredicate(format: "user == %@", currentUser)
        fetchRequest.sortDescriptors = [NSSortDescriptor(keyPath: \JournalEntry.updatedAt, ascending: false)]
        
        let entries: [JournalEntry]
        do {
            entries = try PersistenceController.shared.container.viewContext.fetch(fetchRequest)
        } catch {
            print("Failed to fetch journal entries for insight check: \(error)")
            return false
        }
        
        // Check if we have enough entries to generate insights
        if entries.count < 3 {
            print("Not enough entries (\(entries.count)) to generate meaningful insights")
            return false
        }
        
        // Strategy 1: Check for entries created/modified since last generation
        let contentChangesThreshold = 3 // Number of content changes needed
        var significantChanges = 0
        
        for entry in entries {
            // Count entries created after last generation
            if let createdAt = entry.createdAt, 
               let lastGeneration = lastGenerationTimestamp,
               createdAt > lastGeneration {
                significantChanges += 1
                print("Found new entry created at \(createdAt)")
            }
            
            // Count entries modified after last generation
            else if let updatedAt = entry.updatedAt,
                    let lastGeneration = lastGenerationTimestamp,
                    updatedAt > lastGeneration {
                significantChanges += 1
                print("Found modified entry updated at \(updatedAt)")
            }
        }
        
        if significantChanges >= contentChangesThreshold {
            print("Found \(significantChanges) significant content changes since last generation - will regenerate insights")
            return true
        }
        
        // Strategy 2: Time-based regeneration (weekly refresh)
        if let lastGeneration = lastGenerationTimestamp {
            let daysSinceLastGeneration = Calendar.current.dateComponents([.day], from: lastGeneration, to: Date()).day ?? 0
            
            if daysSinceLastGeneration >= 7 && entries.count > 0 {
                print("It's been \(daysSinceLastGeneration) days since last generation - will regenerate insights")
                return true
            }
        }
        
        // Strategy 3: Fallback - if count is significantly different (handles deletion scenarios)
        let countDifference = abs(currentEntryCount - lastGeneratedEntryCount)
        if countDifference >= 5 {
            print("Significant count difference (\(countDifference)) detected - will regenerate insights")
            return true
        }
        
        print("No significant changes detected - using previously saved insights")
        print("  Current entries: \(currentEntryCount)")
        print("  Last generation count: \(lastGeneratedEntryCount)")
        print("  Content changes: \(significantChanges)")
        print("  Days since last generation: \(Calendar.current.dateComponents([.day], from: lastGenerationTimestamp ?? Date(), to: Date()).day ?? 0)")
        
        return false
    }
    
    // MARK: - Invite Functionality
    
    private func generateInviteToken() {
        guard let firebaseUID = firebaseAuth.currentUserUID else {
            print("❌ No Firebase UID available for invite token generation")
            return
        }
        
        isGeneratingInvite = true
        
        Task {
            do {
                print("=== GENERATING INVITE TOKEN ===")
                print("👤 Current user Firebase UID: \(firebaseUID)")
                
                let tokenId = try await firestoreService.createPendingInvitation(grantedBy: firebaseUID)
                
                await MainActor.run {
                    self.inviteCode = tokenId
                    self.isGeneratingInvite = false
                    self.presentSystemShareSheet(with: tokenId)
                    print("✅ Generated secure invite token and opened system share sheet: \(tokenId)")
                }
                
            } catch {
                await MainActor.run {
                    self.isGeneratingInvite = false
                    print("❌ Error generating invite token: \(error)")
                    // Could show an error alert here
                }
            }
        }
        
        print("=== END INVITE TOKEN GENERATION ===")
    }
    
    // Present the iOS system share sheet directly
    private func presentSystemShareSheet(with tokenId: String) {
        let inviteText = """
        Join me on Tangle! 
        
        Tap this secure link to connect (expires in 24 hours):
        tangle://join/\(tokenId)
        
        If you don't have Tangle yet, let me know and I'll send you the TestFlight invite!
        """
        
        let activityVC = UIActivityViewController(
            activityItems: [inviteText],
            applicationActivities: nil
        )
        
        // Find the topmost view controller to present from
        if let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
           let window = windowScene.windows.first {
            
            var topController = window.rootViewController
            while let presentedViewController = topController?.presentedViewController {
                topController = presentedViewController
            }
            
            // Present the system share sheet directly
            topController?.present(activityVC, animated: true)
        }
    }
    
    private func cleanupExpiredTokens() {
        Task {
            do {
                try await firestoreService.cleanupExpiredInvitations()
                print("✅ Cleaned up expired invitation tokens")
            } catch {
                print("❌ Error cleaning up expired tokens: \(error)")
            }
        }
    }
    
    // Force regenerate insights (for testing and manual refresh)
    private func forceRegenerateInsights() async {
        guard let currentUser = currentUser else {
            print("No current user found - cannot force regenerate insights")
            return
        }
        
        print("🔄 FORCE REGENERATING INSIGHTS")
        
        // Set generating state
        await MainActor.run {
            isGeneratingInsights = true
        }
        
        do {
            // Generate reflections using the new insights API
            let reflectionData = try await callInsightsAPI(type: "reflections", userName: currentUser.name ?? "User")
            let generatedReflections = parseInsightsReflections(from: reflectionData)
            
            // Generate themes using the new insights API
            let themeData = try await callInsightsAPI(type: "themes", userName: currentUser.name ?? "User")
            let generatedThemes = parseInsightsThemes(from: themeData)
            
            // Update the UI
            await MainActor.run {
                // Update reflections and themes directly
                self.reflections = generatedReflections
                self.themes = generatedThemes
                
                // Update tracking data
                self.lastGeneratedEntryCount = journalEntryCount
                self.lastGenerationTimestamp = Date()
                
                // Save to UserDefaults
                saveInsights()
                isGeneratingInsights = false
                
                print("✅ FORCE REGENERATION COMPLETE")
                print("  Generated \(generatedReflections.count) reflections")
                print("  Generated \(generatedThemes.count) themes")
            }
        } catch {
            print("❌ Error force generating insights: \(error)")
            
            // Reset generating state in case of error
            await MainActor.run {
                isGeneratingInsights = false
            }
        }
    }
    
    // MARK: - Personal Notes Functions
    
    @MainActor
    private func loadPersonalNote() async {
        guard let tangleOwnerUID = tangleOwnerUID else {
            print("❌ Cannot load personal note - no tangle owner UID")
            return
        }
        
        isLoadingNote = true
        
        do {
            let note = try await firestoreService.loadPersonalNote(for: tangleOwnerUID)
            personalNotes = note ?? ""
            print("✅ Loaded personal note: \(note != nil ? "found" : "empty")")
        } catch {
            print("❌ Error loading personal note: \(error)")
            personalNotes = ""
        }
        
        isLoadingNote = false
    }
    
    private func savePersonalNote() {
        guard let tangleOwnerUID = tangleOwnerUID else {
            print("❌ Cannot save personal note - no tangle owner UID")
            return
        }
        
        // Cancel any pending save
        saveWorkItem?.cancel()
        
        // Show saving status immediately
        saveStatus = .saving
        
        // Create a new work item with a delay
        let workItem = DispatchWorkItem {
            Task {
                do {
                    try await self.firestoreService.savePersonalNote(for: tangleOwnerUID, note: self.personalNotes)
                    print("✅ Auto-saved personal note")
                    
                    // Update UI on main thread
                    await MainActor.run {
                        self.saveStatus = .saved
                        self.saveWorkItem = nil
                        
                        // Hide the "Saved!" message after 2 seconds
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                            if self.saveStatus == .saved {
                                self.saveStatus = .idle
                            }
                        }
                    }
                } catch {
                    print("❌ Error saving personal note: \(error)")
                    
                    // Update UI on main thread
                    await MainActor.run {
                        self.saveStatus = .error
                        self.saveWorkItem = nil
                        
                        // Hide the error message after 3 seconds
                        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                            if self.saveStatus == .error {
                                self.saveStatus = .idle
                            }
                        }
                    }
                }
            }
        }
        
        saveWorkItem = workItem
        
        // Execute the work item after a 2-second delay
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: workItem)
    }
}

// Section header component for the profile view
struct SectionHeader: View {
    let title: String
    var date: Date? = nil
    
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
            Text(title)
                .font(.title3)
                .fontWeight(.bold)
                
                Spacer()
                
                if let date = date {
                    Text(formatDate(date))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
                .padding(.horizontal)
                .padding(.top, 8)
            
            Divider()
                .padding(.horizontal)
        }
    }
    
    private func formatDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        return formatter.string(from: date)
    }
}

// Settings View
struct SettingsView: View {
    @Environment(\.managedObjectContext) private var viewContext
    @Environment(\.dismiss) private var dismiss
    
    // Fetch the current user
    @FetchRequest(
        sortDescriptors: [NSSortDescriptor(keyPath: \User.createdAt, ascending: true)],
        predicate: NSPredicate(format: "ANY tangle.conversations.isWithOwnTangle == YES"),
        animation: .default)
    private var users: FetchedResults<User>
    
    // Fetch all users for debug mode
    @FetchRequest(
        sortDescriptors: [NSSortDescriptor(keyPath: \User.name, ascending: true)],
        animation: .default)
    private var allUsers: FetchedResults<User>
    
    @State private var userName: String = ""
    @State private var isEditingName: Bool = false
    @State private var showLogoutConfirmation = false
    @State private var showDeleteConfirmation = false
    

    
    // Debug state
    @State private var showDebugOptions = false
    @State private var selectedTestUser: User? = nil
    @State private var showingAddConnectionSheet = false
    @State private var debugMessage: String? = nil
    

    
    // Form states
    @State private var notificationsEnabled = true
    @State private var privacyMode = "Trusted Connections"
    @State private var theme = "Light"
    @State private var journalingReminders = true
    @State private var remindersTime = Date()
    
    // Find the current user who has journal entries or is the main user
    private var currentUser: User? {
        // First try to find a user with journal entries
        let userWithEntries = users.first { user in
            return (user.journalEntries?.count ?? 0) > 0
        }
        
        // If found, use that user (most likely the main user)
        if let userWithEntries = userWithEntries {
            return userWithEntries
        }
        
        // Otherwise use the first user which should be the main one
        return users.first
    }
    
    // Computed property to get the Firebase display name
    private var firebaseDisplayName: String {
        return Auth.auth().currentUser?.displayName ?? "User"
    }
    
    // Function to sync Firebase displayName to Core Data for current user
    private func syncFirebaseNameToCoreData() {
        guard let firebaseUser = Auth.auth().currentUser else { 
            print("⚠️ SettingsView: Cannot sync - no Firebase user")
            return 
        }
        
        let firebaseUID = firebaseUser.uid
        print("🔍 SettingsView: Attempting to sync name for UID '\(firebaseUID)'")
        
        // Fetch name from Firestore since Firebase Auth displayName can be nil
        Task {
            do {
                let db = Firestore.firestore()
                let userDoc = try await db.collection("users").document(firebaseUID).getDocument()
                
                if userDoc.exists, let userData = userDoc.data(), let firestoreName = userData["name"] as? String {
                    print("🔍 SettingsView: Found Firestore name '\(firestoreName)'")
                    
                    // Update Core Data on main thread
                    await MainActor.run {
                        self.updateCoreDataUserName(firebaseUID: firebaseUID, newName: firestoreName)
                    }
                } else {
                    print("⚠️ SettingsView: No name found in Firestore for UID '\(firebaseUID)'")
                }
            } catch {
                print("❌ SettingsView: Error fetching Firestore user: \(error)")
            }
        }
    }
    
    // Helper function to update Core Data user name
    private func updateCoreDataUserName(firebaseUID: String, newName: String) {
        let fetchRequest: NSFetchRequest<User> = User.fetchRequest()
        fetchRequest.predicate = NSPredicate(format: "appleID == %@", firebaseUID)
        
        do {
            let users = try viewContext.fetch(fetchRequest)
            
            if let coreDataUser = users.first {
                let currentName = coreDataUser.name ?? "nil"
                print("🔍 SettingsView: Found Core Data user with current name '\(currentName)'")
                
                if currentName != newName {
                    print("🔄 SettingsView: Updating Core Data name from '\(currentName)' to '\(newName)'")
                    coreDataUser.name = newName
                    
                    do {
                        try viewContext.save()
                        print("✅ SettingsView: Successfully synced Firestore name to Core Data")
                    } catch {
                        print("❌ SettingsView: Error saving Core Data: \(error)")
                    }
                } else {
                    print("✅ SettingsView: Names already match, no sync needed")
                }
            } else {
                print("⚠️ SettingsView: No Core Data user found with Firebase UID '\(firebaseUID)'")
            }
        } catch {
            print("❌ SettingsView: Error fetching Core Data user: \(error)")
        }
    }

    var body: some View {
        NavigationView {
            Form {
                // User Profile Section
                Section(header: Text("Profile")) {
                    if isEditingName {
                        TextField("Your Name", text: $userName)
                            .textFieldStyle(RoundedBorderTextFieldStyle())
                    } else {
                    HStack {
                            Text("Name")
                        Spacer()
                            Text(firebaseDisplayName)
                                .foregroundColor(.gray)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            userName = firebaseDisplayName
                            isEditingName = true
                        }
                    }
                    
                    if isEditingName {
                        Button("Save Name") {
                            // Note: Name changes should be handled via Firebase Auth profile updates
                            // For now, just update Core Data but inform the user
                            if let user = currentUser {
                                user.name = userName
                                
                                do {
                                    try viewContext.save()
                                    isEditingName = false
                                    print("⚠️ Name updated in Core Data only. Firebase displayName remains unchanged.")
                                } catch {
                                    print("Error saving user name: \(error)")
                                }
                            }
                        }
                    }
                }
                
                // App Info Section  
                Section(header: Text("App Info")) {
                    HStack {
                        Text("API Status")
                        Spacer()
                        Text("Connected to Vercel")
                            .foregroundColor(.green)
                    }
                }
                
                // Debug section - only show in DEBUG builds
                #if DEBUG
                Section(header: Text("Debug Options")) {
                    Button("Toggle Debug Mode") {
                        showDebugOptions.toggle()
                        // Save debug mode state to UserDefaults
                        UserDefaults.standard.set(showDebugOptions, forKey: "tangle_debug_mode_enabled")
                    }
                    
                    if showDebugOptions {
                        // Generate test users
                        Button("Create Test Users") {
                            createTestUsers()
                        }
                        
                        // Switch between users
                        Picker("Switch User", selection: $selectedTestUser) {
                            Text("None").tag(nil as User?)
                            ForEach(allUsers) { user in
                                Text(user.name ?? "Unnamed User").tag(user as User?)
                            }
                        }
                        .onChange(of: selectedTestUser) { _, newUser in
                            switchToUser(newUser)
                        }
                        
                        // Current user indicator
                        if let testUserId = UserDefaults.standard.string(forKey: "currentTestUserId"),
                           let currentTestUser = allUsers.first(where: { $0.id?.uuidString == testUserId }) {
                            HStack {
                                Text("Currently using:")
                                Spacer()
                                Text(currentTestUser.name ?? "Unknown User")
                                    .foregroundColor(.blue)
                                    .fontWeight(.semibold)
                            }
                        }
                        
                        // Share Tangle with contacts
                        Button("Share Tangle with Contacts") {
                            showingAddConnectionSheet = true
                        }
                        .disabled(currentUser == nil)
                        
                        // Reset test data
                        Button("Reset All Test Data") {
                            showDeleteConfirmation = true
                        }
                        .foregroundColor(.red)
                        
                        // Show debug messages
                        if let message = debugMessage {
                            Text(message)
                                .font(.footnote)
                                .foregroundColor(.blue)
                        }
                    }
                }
                #endif
                
                // About Section
                Section(header: Text("About")) {
                    HStack {
                        Text("Version")
                        Spacer()
                        Text("1.0")
                            .foregroundColor(.gray)
                    }
                }
                
                // Privacy section
                Section(header: Text("Privacy")) {
                    Picker("Who can see my Tangle", selection: $privacyMode) {
                        Text("Trusted Connections").tag("Trusted Connections")
                        Text("Selected Connections").tag("Selected Connections")
                        Text("No One").tag("No One")
                    }
                    
                    Toggle("Show read receipts", isOn: .constant(true))
                }
                
                // Appearance section
                Section(header: Text("Appearance")) {
                    Picker("Theme", selection: $theme) {
                        Text("Light").tag("Light")
                        Text("Dark").tag("Dark")
                        Text("System").tag("System")
                    }
                    
                    NavigationLink(destination: Text("Font Size Settings")) {
                        Text("Font Size")
                    }
                }
                
                // Notifications section
                Section(header: Text("Notifications")) {
                    Toggle("Notifications", isOn: $notificationsEnabled)
                    
                    if notificationsEnabled {
                        Toggle("Journaling Reminders", isOn: $journalingReminders)
                        
                        if journalingReminders {
                            DatePicker("Time", selection: $remindersTime, displayedComponents: .hourAndMinute)
                        }
                        
                        Toggle("New Tangle Insights", isOn: .constant(true))
                        Toggle("Connection Requests", isOn: .constant(true))
                    }
                }
                
                // Data section
                Section(header: Text("Data")) {
                    NavigationLink(destination: Text("Export Data")) {
                        Text("Export Journal Data")
                    }
                    
                    Button(action: {
                        showDeleteConfirmation = true
                    }) {
                        Text("Delete All Data")
                            .foregroundColor(.red)
                    }
                }
                
                // About section
                Section(header: Text("About")) {
                    NavigationLink(destination: Text("Privacy Policy")) {
                        Text("Privacy Policy")
                    }
                    
                    NavigationLink(destination: Text("Terms of Service")) {
                        Text("Terms of Service")
                    }
                    
                    NavigationLink(destination: Text("Help & Support")) {
                        Text("Help & Support")
                    }
                }
            }
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
                
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .alert("Delete All Data", isPresented: $showDeleteConfirmation) {
                Button("Cancel", role: .cancel) { }
                Button("Delete", role: .destructive) {
                    if showDebugOptions {
                        resetAllTestData()
                    } else {
                        // Normal delete action would go here
                    }
                }
            } message: {
                Text(showDebugOptions 
                     ? "This will delete all test users, their journal entries, and Tangle data. This action cannot be undone."
                     : "This will permanently delete all your journal entries and Tangle data. This action cannot be undone.")
            }
                    .sheet(isPresented: $showingAddConnectionSheet) {
            AddConnectionView()
        }
            .onAppear {
                // Sync Firebase displayName to Core Data when settings appear
                syncFirebaseNameToCoreData()
                
                // Load debug mode state from UserDefaults
                showDebugOptions = UserDefaults.standard.bool(forKey: "tangle_debug_mode_enabled")
                
                // Set the selected user to match what's in UserDefaults
                if let testUserIdString = UserDefaults.standard.string(forKey: "currentTestUserId"),
                   let _ = UUID(uuidString: testUserIdString) {
                    // Find the matching user in allUsers
                    selectedTestUser = allUsers.first(where: { $0.id?.uuidString == testUserIdString })
                    
                    if selectedTestUser == nil {
                        print("Warning: Current test user ID \(testUserIdString) not found in available users")
                    }
                } else {
                    selectedTestUser = nil
                }
            }
        }
        .colorScheme(.light)
}
    
    // Create test users with sample journal entries
    private func createTestUsers() {
        let names = ["Alice", "Bob", "Charlie"]
        var createdCount = 0
        
        for name in names {
            // Check if user already exists
            let fetchRequest: NSFetchRequest<User> = User.fetchRequest()
            fetchRequest.predicate = NSPredicate(format: "name == %@", name)
            
            do {
                let existingUsers = try viewContext.fetch(fetchRequest)
                if !existingUsers.isEmpty {
                    continue // Skip if user already exists
                }
                
                // Create new user
                let user = User(context: viewContext)
                user.id = UUID()
                user.name = name
                user.createdAt = Date()
                user.status = "active" // Test users are active
                
                // Create a Tangle for the user
                let tangle = Tangle(context: viewContext)
                tangle.id = UUID()
                tangle.lastUpdated = Date()
                tangle.user = user
                user.tangle = tangle
                
                // Create a conversation with the user's own Tangle
                let conversation = TangleConversation(context: viewContext)
                conversation.id = UUID()
                conversation.isWithOwnTangle = true
                conversation.lastUpdated = Date()
                conversation.user = user
                conversation.tangle = tangle
                
                // Add journal entries with personality-specific content
                createJournalEntriesForUser(user, withPersonality: name)
                
                createdCount += 1
            } catch {
                print("Error checking for existing user: \(error)")
            }
        }
        
        // Save changes
        do {
            try viewContext.save()
            debugMessage = "Created \(createdCount) test users"
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                debugMessage = nil
            }
        } catch {
            print("Error saving test users: \(error)")
            debugMessage = "Error: \(error.localizedDescription)"
        }
    }
    
    // Create journal entries with personality-specific content
    private func createJournalEntriesForUser(_ user: User, withPersonality name: String) {
        let entryCount = 5
        var content = ""
        
        switch name {
        case "Alice":
            content = "I've been thinking a lot about sustainable living lately. My goal this year is to reduce my carbon footprint by making small changes to my daily habits. Today I went to the farmers market and bought local produce instead of shopping at the supermarket. I'm also considering starting a small garden on my balcony.\n\nI've been reading this fascinating book about climate change and individual action. While I know my personal changes won't solve the global crisis, I believe in doing my part and hopefully inspiring others around me."
        case "Bob":
            content = "Had an intense workout session today. Pushed my limits on the bench press and finally hit a new personal record. The gym has become my sanctuary - a place where I can challenge myself and see tangible results from consistent effort.\n\nI've been experimenting with a new protein-rich diet to support my training. Some people think I'm too focused on fitness, but they don't understand how it grounds me and gives me structure. Physical discipline translates to mental discipline in my experience."
        case "Charlie":
            content = "Spent the evening coding a side project - a small game I've been working on for fun. Lost track of time completely and suddenly realized it was 2am! There's something about being in the flow state when programming that I find almost meditative.\n\nI've been contemplating a career change to focus more on creative tech projects. The corporate world pays well but doesn't always allow for the innovation and experimentation I crave. Maybe it's time to take a risk and pursue something that aligns better with my interests."
        default:
            content = "This is a sample journal entry for testing purposes."
        }
        
        // Create entries with slight variations
        for i in 1...entryCount {
            let entry = JournalEntry(context: viewContext)
            entry.id = UUID()
            
            // Personalized titles
            switch name {
            case "Alice":
                entry.title = ["Sustainability Thoughts", "Eco-Friendly Living", "Environmental Reflections", "Green Initiatives", "Climate Action"][i-1]
            case "Bob":
                entry.title = ["Workout Progress", "Fitness Journey", "Physical Training", "Gym Reflections", "Health Goals"][i-1]
            case "Charlie":
                entry.title = ["Coding Session", "Tech Projects", "Programming Ideas", "Developer Journey", "Creative Coding"][i-1]
            default:
                entry.title = "Test Entry \(i)"
            }
            
            // Add content with slight variations to make it more realistic
            let modifiers = [
                " I wonder if this approach makes sense in the long run.",
                " I'm feeling optimistic about the progress I'm making.",
                " This is challenging but rewarding.",
                " I need to remember to stay consistent with these efforts.",
                " Sometimes I doubt myself, but I keep pushing forward."
            ]
            
            entry.content = content + (i <= modifiers.count ? modifiers[i-1] : "")
            entry.createdAt = Date().addingTimeInterval(-Double(i * 86400)) // Entries from past days
            entry.updatedAt = entry.createdAt
            entry.user = user
        }
    }
    
    // Switch to a different test user
    private func switchToUser(_ user: User?) {
        if let user = user {
            // Create a UserDefaults entry to track the currently selected test user
            UserDefaults.standard.set(user.id?.uuidString, forKey: "currentTestUserId")
            debugMessage = "Switched to user: \(user.name ?? "Unknown")"
            
            // Post notification to inform other views of the change
            NotificationCenter.default.post(name: NSNotification.Name("TestUserChanged"), object: nil)
        } else {
            // Clear the override
            UserDefaults.standard.removeObject(forKey: "currentTestUserId")
            debugMessage = "Switched to default user"
            
            // Post notification to inform other views of the change
            NotificationCenter.default.post(name: NSNotification.Name("TestUserChanged"), object: nil)
        }
        
        // Force view dismissal to trigger reloads
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            dismiss()
        }
        
        // Display message briefly
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            debugMessage = nil
        }
    }
    
    // Share current user's Tangle with another user
    private func shareWithUser(_ targetUser: User) {
        // Use the selected test user instead of the main user
        let sharingUser: User? = selectedTestUser ?? currentUser
        
        guard let sharingUser = sharingUser, let tangle = sharingUser.tangle else {
            debugMessage = "Error: No valid sharing user or Tangle to share"
            return
        }
        
        // Print debug info
        print("DEBUG SHARE: Attempting to share Tangle:")
        print("  - From TEST user: \(sharingUser.name ?? "Unknown") (ID: \(sharingUser.id?.uuidString ?? "nil"))")
        print("  - To user: \(targetUser.name ?? "Unknown") (ID: \(targetUser.id?.uuidString ?? "nil"))")
        print("  - Using selected test user: \(selectedTestUser?.name ?? "None")")
        
        // Check if permission already exists
        let fetchRequest: NSFetchRequest<TanglePermission> = TanglePermission.fetchRequest()
        fetchRequest.predicate = NSPredicate(format: "grantedBy == %@ AND grantedTo == %@", sharingUser, targetUser)
        
        do {
            let existingPermissions = try viewContext.fetch(fetchRequest)
            
            if !existingPermissions.isEmpty {
                debugMessage = "Permission already exists"
                print("DEBUG SHARE: Permission already exists")
            } else {
                // Create new permission
                let permission = TanglePermission(context: viewContext)
                permission.id = UUID()
                permission.createdAt = Date()
                permission.grantedBy = sharingUser  // Use the selected test user
                permission.grantedTo = targetUser
                permission.tangle = tangle
                
                // Before saving, check for any issues with relationships
                if permission.grantedBy == nil || permission.grantedTo == nil || permission.tangle == nil {
                    print("DEBUG SHARE ERROR: One or more relationships are nil:")
                    print("  - grantedBy: \(permission.grantedBy != nil ? "set" : "nil")")
                    print("  - grantedTo: \(permission.grantedTo != nil ? "set" : "nil")")
                    print("  - tangle: \(permission.tangle != nil ? "set" : "nil")")
                }
                
                // Save and verify
                try viewContext.save()
                
                // Verify the permission was saved with correct ID
                print("DEBUG SHARE: Created permission with ID: \(permission.id?.uuidString ?? "nil")")
                
                // Print all permissions after saving
                let allRequest = TanglePermission.fetchRequest()
                let allPermissions = try viewContext.fetch(allRequest)
                print("DEBUG SHARE: Total permissions in database after save: \(allPermissions.count)")
                
                debugMessage = "Shared \(sharingUser.name ?? "your") Tangle with \(targetUser.name ?? "user")"
                
                // Notify other views that sharing is completed
                NotificationCenter.default.post(
                    name: NSNotification.Name("TangleSharingCompleted"), 
                    object: nil
                )
            }
        } catch {
            print("DEBUG SHARE ERROR: Failed to share Tangle: \(error)")
            debugMessage = "Error: \(error.localizedDescription)"
        }
        
        // Display message briefly
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            debugMessage = nil
        }
    }
    
    // Reset all test data
    private func resetAllTestData() {
        // Clear the test user override
        UserDefaults.standard.removeObject(forKey: "currentTestUserId")
        
        // Delete all test users (keeping the main user)
        let mainUserId = currentUser?.id
        
        let fetchRequest: NSFetchRequest<User> = User.fetchRequest()
        if let mainUserId = mainUserId {
            fetchRequest.predicate = NSPredicate(format: "id != %@", mainUserId as CVarArg)
        }
        
        do {
            let testUsers = try viewContext.fetch(fetchRequest)
            
            for user in testUsers {
                viewContext.delete(user)
            }
            
            try viewContext.save()
            debugMessage = "Deleted \(testUsers.count) test users"
            
            // Clear selected test user
            selectedTestUser = nil
        } catch {
            print("Error deleting test users: \(error)")
            debugMessage = "Error: \(error.localizedDescription)"
        }
        
        // Display message briefly
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            debugMessage = nil
        }
    }
}

// SwiftUI-native animated GIF view
struct AnimatedGIFView: View {
    let gifName: String
    @State private var imageData: Data? = nil
    @State private var currentFrameIndex: Int = 0
    @State private var frames: [Image] = []
    @State private var delays: [Double] = []
    
    var body: some View {
        Group {
            if let frame = frames.count > currentFrameIndex ? frames[currentFrameIndex] : nil {
                frame
                    .resizable()
                    .scaledToFit()
                    .onAppear {
                        animateGIF()
                    }
            } else {
                // Fallback while loading or if the GIF can't be loaded
                Image("tangle")
                    .resizable()
                    .scaledToFit()
            }
        }
        .onAppear(perform: loadGIF)
    }
    
    private func loadGIF() {
        guard frames.isEmpty else { return } // Already loaded
        
        // Load the GIF data from the app bundle
        if let path = Bundle.main.path(forResource: gifName, ofType: "gif"),
           let data = try? Data(contentsOf: URL(fileURLWithPath: path)) {
            self.imageData = data
            parseGIF(data: data)
        }
    }
    
    private func parseGIF(data: Data) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return }
        
        let count = CGImageSourceGetCount(source)
        var images: [Image] = []
        var frameTimes: [Double] = []
        
        // Extract each frame and its duration
        for i in 0..<count {
            if let cgImage = CGImageSourceCreateImageAtIndex(source, i, nil) {
                let swiftUIImage = Image(decorative: cgImage, scale: 1.0)
                images.append(swiftUIImage)
                
                // Get frame timing
                if let properties = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [String: Any],
                   let gifProperties = properties[kCGImagePropertyGIFDictionary as String] as? [String: Any] {
                    let duration = gifProperties[kCGImagePropertyGIFDelayTime as String] as? Double ?? 0.1
                    frameTimes.append(duration)
                } else {
                    frameTimes.append(0.1) // Default to 0.1 seconds if timing info not available
                }
            }
        }
        
        self.frames = images
        self.delays = frameTimes
        
        // Start animating if we loaded frames
        if !images.isEmpty {
            currentFrameIndex = 0
            animateGIF()
        }
    }
    
    private func animateGIF() {
        guard !frames.isEmpty, !delays.isEmpty else { return }
        
        // Get delay for current frame (use 0.1s as a fallback)
        let delay = delays.count > currentFrameIndex ? delays[currentFrameIndex] : 0.1
        
        // Schedule the next frame
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            // Advance to next frame, loop back to 0 if at the end
            currentFrameIndex = (currentFrameIndex + 1) % frames.count
            // Continue animation
            animateGIF()
        }
    }
}

// Coordinator class for handling Sign in with Apple callbacks
class AppleSignInCoordinator: NSObject, ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding {
    var authView: AuthenticationView?
    var viewContext: NSManagedObjectContext?
    
    override init() {
        super.init()
    }
    
    func setAuthView(_ view: AuthenticationView, context: NSManagedObjectContext) {
        self.authView = view
        self.viewContext = context
    }
    
    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        // Return the key window as the presentation anchor
        let scenes = UIApplication.shared.connectedScenes
        let windowScene = scenes.first as? UIWindowScene
        return windowScene?.windows.first { $0.isKeyWindow } ?? UIWindow()
    }
    
    func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
        if let appleIDCredential = authorization.credential as? ASAuthorizationAppleIDCredential {
            // Get user identifier
            let userIdentifier = appleIDCredential.user
            
            // Save the user identifier in UserDefaults for future sign-ins
            UserDefaults.standard.set(userIdentifier, forKey: "appleUserIdentifier")
            
            // Get optional user details
            let givenName = appleIDCredential.fullName?.givenName
            let familyName = appleIDCredential.fullName?.familyName
            let email = appleIDCredential.email
            
            // Create or update the full name
            let fullName = [givenName, familyName].compactMap { $0 }.joined(separator: " ")
            
            // Create user entity if needed
            if let context = viewContext {
                createUserIfNeeded(in: context, withAppleID: userIdentifier, name: fullName, email: email)
                
                // If we didn't get a name from Apple, we'll need to ask the user later
                // Save this info for the ContentView to handle
                if fullName.isEmpty {
                    UserDefaults.standard.set(true, forKey: "needsNameInput")
                }
            }
            
            // Hide loading and show authenticated state
            DispatchQueue.main.async {
                withAnimation {
                    self.authView?.isLoading = false
                    self.authView?.isAuthenticated = true
                }
            }
        }
    }
    
    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        // Handle error
        print("Sign in with Apple error: \(error.localizedDescription)")
        
        DispatchQueue.main.async {
            withAnimation {
                self.authView?.isLoading = false
            }
        }
    }
    
    // Create a User entity if one doesn't exist
    private func createUserIfNeeded(in context: NSManagedObjectContext, withAppleID appleID: String, name: String, email: String?) {
        let fetchRequest: NSFetchRequest<User> = User.fetchRequest()
        fetchRequest.predicate = NSPredicate(format: "appleID == %@", appleID)
        
        do {
            let results = try context.fetch(fetchRequest)
            
            if results.isEmpty {
                // Check if there's an invited user with this email or name
                if let email = email {
                    let invitedFetchRequest: NSFetchRequest<User> = User.fetchRequest()
                    invitedFetchRequest.predicate = NSPredicate(format: "status == %@ AND name == %@", "invited", name.isEmpty ? email : name)
                    
                    let invitedUsers = try context.fetch(invitedFetchRequest)
                    if let invitedUser = invitedUsers.first {
                        // Upgrade invited user to active
                        invitedUser.appleID = appleID
                        invitedUser.status = "active"
                        if !name.isEmpty {
                            invitedUser.name = name
                        }
                        
                        // Create their Tangle now that they've signed up
                        let tangle = Tangle(context: context)
                        tangle.id = UUID()
                        tangle.lastUpdated = Date()
                        tangle.user = invitedUser
                        invitedUser.tangle = tangle
                        
                        // Create a conversation with their own Tangle
                        let conversation = TangleConversation(context: context)
                        conversation.id = UUID()
                        conversation.isWithOwnTangle = true
                        conversation.lastUpdated = Date()
                        conversation.user = invitedUser
                        conversation.tangle = tangle
                        
                        try context.save()
                        print("Upgraded invited user to active with Apple ID: \(appleID)")
                        return
                    }
                }
                // No user exists, create one
                let user = User(context: context)
                user.id = UUID()
                user.name = name.isEmpty ? "User" : name
                user.createdAt = Date()
                user.appleID = appleID  // Now we have this attribute in our model
                user.status = "active" // Mark as active since they signed up
                
                if let email = email {
                    UserDefaults.standard.set(email, forKey: "currentUserEmail")
                }
                
                // Create a Tangle for the user
                let tangle = Tangle(context: context)
                tangle.id = UUID()
                tangle.lastUpdated = Date()
                
                // Link the Tangle to the User
                tangle.user = user
                user.tangle = tangle
                
                // Create a conversation with the user's own Tangle
                let conversation = TangleConversation(context: context)
                conversation.id = UUID()
                conversation.isWithOwnTangle = true
                conversation.lastUpdated = Date()
                conversation.user = user
                conversation.tangle = tangle
                
                do {
                    try context.save()
                    print("Created user with Apple ID: \(appleID) and tangle")
                } catch {
                    print("Error creating user: \(error)")
                }
            } else {
                // User exists - update name if we received one from Apple and current name is generic
                let existingUser = results.first!
                if !name.isEmpty && (existingUser.name == "User" || existingUser.name == nil) {
                    existingUser.name = name
                    try context.save()
                    print("Updated existing user's name from Apple ID")
                }
                print("User with Apple ID: \(appleID) already exists")
            }
        } catch {
            print("Error checking for existing user: \(error)")
        }
    }
}

// Authentication View
struct AuthenticationView: View {
    @Binding var isAuthenticated: Bool
    @Environment(\.managedObjectContext) private var viewContext
    @ObservedObject var firebaseAuth: FirebaseAuthService
    
    // Loading overlay
    @State var isLoading: Bool = false
    
    // Keep strong references to prevent deallocation
    @State private var appleSignInDelegate: AppleSignInDelegate?
    @State private var presentationContextProvider: AppleSignInPresentationContextProvider?
    
    var body: some View {
        VStack(alignment: .leading) {
            // Top section with logo and text stacked vertically
            VStack(alignment: .leading, spacing: 8) {
                // Logo
                AnimatedGIFView(gifName: "animated_logo")
                    .frame(width: 65, height: 65)
                    .padding(.top, 70)
                
                // Main title and subtitle
                VStack(alignment: .leading, spacing: 6) {
                    Text("Let your feelings do the talking.")
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundColor(.black)
                    
                    Text("Log in to your Tangle account")
                        .font(.system(size: 24))
                        .foregroundColor(Color.black.opacity(0.6))
                }
            }
            .padding(.horizontal, 30)
            
            // Placeholder for illustration to be added later
            Spacer()
                .frame(height: 280)
            
            // Spacer that pushes content to bottom of screen
            Spacer()
            
            // Bottom action area - button closer to terms
            VStack(spacing: 14) {
                // Sign in with Apple button
                Button(action: {
                    // Handle Apple sign in
                    authenticateWithApple()
                }) {
                    HStack {
                        Image(systemName: "apple.logo")
                            .font(.title3)
                            .foregroundColor(.white)
                        
                        Text("Continue with Apple")
                            .font(.headline)
                            .foregroundColor(.white)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Color.black)
                    .cornerRadius(4)
                }
                .padding(.horizontal, 30)
                
                // Terms and policies text
                VStack(spacing: 4) {
                    Text("By continuing, you acknowledge that you understand and agree to the")
                        .foregroundColor(Color.black.opacity(0.6))
                        .font(.footnote)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 30)
                    
                    HStack(spacing: 4) {
                        Link("Terms & Conditions", destination: URL(string: "https://example.com/terms")!)
                            .font(.footnote)
                            .foregroundColor(.blue)
                        
                        Text("and")
                            .foregroundColor(Color.black.opacity(0.6))
                            .font(.footnote)
                        
                        Link("Privacy Policy", destination: URL(string: "https://example.com/privacy")!)
                            .font(.footnote)
                            .foregroundColor(.blue)
                    }
                }
            }
            .padding(.bottom, 40)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 0.98, green: 0.97, blue: 0.96))
        .loadingOverlay(isLoading: isLoading, message: "Signing in...")
    }
    
    func authenticateWithApple() {
        // Show loading state
        withAnimation {
            isLoading = true
        }
        
        // Create and store strong references
        let delegate = AppleSignInDelegate(firebaseAuth: firebaseAuth, onComplete: { success in
            DispatchQueue.main.async {
                withAnimation {
                    self.isLoading = false
                    if success {
                        self.isAuthenticated = true
                    }
                }
                // Clear the strong references after completion
                self.appleSignInDelegate = nil
                self.presentationContextProvider = nil
            }
        })
        
        let contextProvider = AppleSignInPresentationContextProvider()
        
        // Store strong references
        self.appleSignInDelegate = delegate
        self.presentationContextProvider = contextProvider
        
        // Use Firebase Auth Service
        let request = firebaseAuth.startSignInWithAppleFlow()
        
        let authorizationController = ASAuthorizationController(authorizationRequests: [request])
        authorizationController.delegate = delegate
        authorizationController.presentationContextProvider = contextProvider
        authorizationController.performRequests()
    }
}

// Helper delegate for Apple Sign In with Firebase
class AppleSignInDelegate: NSObject, ASAuthorizationControllerDelegate {
    let firebaseAuth: FirebaseAuthService
    let onComplete: (Bool) -> Void
    
    init(firebaseAuth: FirebaseAuthService, onComplete: @escaping (Bool) -> Void) {
        self.firebaseAuth = firebaseAuth
        self.onComplete = onComplete
    }
    
    func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
        Task {
            do {
                try await firebaseAuth.signInWithApple(authorization: authorization)
                onComplete(true)
            } catch {
                print("Firebase Auth error: \(error)")
                onComplete(false)
            }
        }
    }
    
    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        print("Apple Sign In error: \(error)")
        onComplete(false)
    }
}

// Helper presentation context provider
class AppleSignInPresentationContextProvider: NSObject, ASAuthorizationControllerPresentationContextProviding {
    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes
        let windowScene = scenes.first as? UIWindowScene
        return windowScene?.windows.first { $0.isKeyWindow } ?? UIWindow()
    }
}

struct ContentView: View {
    @Environment(\.managedObjectContext) private var viewContext
    
    // Use Firebase Auth Service
    @StateObject private var firebaseAuth = FirebaseAuthService()
    
    // Add Firestore Service for data synchronization
    @StateObject private var firestoreService = FirestoreService()
    
    // Authentication state - now bound to Firebase Auth
    @State private var isAuthenticated: Bool = false

    // For asking user's name if Apple didn't provide it
    @State private var showNamePrompt: Bool = false
    @State private var userNameInput: String = ""

    // For test user selection in debug mode
    @State private var currentTestUserId: UUID? = nil

    // Use proper FetchRequest for JournalEntry entity with dynamic predicate
    @FetchRequest private var journalEntries: FetchedResults<JournalEntry>
    
    // Fetch User entity with dynamic predicate
    @FetchRequest private var users: FetchedResults<User>
    
    // Fetch JournalPrompt entities
    @FetchRequest(
        sortDescriptors: [
            NSSortDescriptor(keyPath: \JournalPrompt.category, ascending: true),
            NSSortDescriptor(keyPath: \JournalPrompt.sortOrder, ascending: true)
        ],
        predicate: NSPredicate(format: "isActive == YES")
    )
    private var journalPrompts: FetchedResults<JournalPrompt>
    
    // For user profile
    @State private var isShowingProfile: Bool = false
    
    // Local state for UI
    @State private var isMenuOpen: Bool = false
    @State private var currentView: String = "Journal"
    @State private var isShowingEditor: Bool = false
    @State private var selectedEntry: JournalEntry? = nil
    @State private var expandedID: UUID? = nil
    @State private var journalSearchText: String = ""
    @State private var tanglesSearchText: String = ""
    @State private var isSearching: Bool = false
    
    // For onboarding carousel
    @State private var currentOnboardingPage: Int = 0
    @State private var hasRequestedNotifications: Bool = false
    @State private var hasRequestedContacts: Bool = false
    
    // For testing empty states
    @State private var showEmptyStates: Bool = false // Changed to false
    @State private var showingDeleteAlert: Bool = false
    @State private var entryToDelete: JournalEntry? = nil
    
    // For demonstrating loading state
    @State private var isLoading: Bool = false
    
    // For invite functionality
    @State private var showingInviteSheet: Bool = false
    @State private var inviteCode: String = ""
    @State private var showingInviteSuccess: Bool = false
    @State private var isGeneratingInvite: Bool = false
    
    // Initialize with dynamic fetch requests
    init() {
        // Check for selected test user in UserDefaults
        if let testUserIdString = UserDefaults.standard.string(forKey: "currentTestUserId"),
           let testUserId = UUID(uuidString: testUserIdString) {
            self._currentTestUserId = State(initialValue: testUserId)
            
            // Journal entries predicate for test user
            let entriesPredicate = NSPredicate(format: "user.id == %@", testUserId as CVarArg)
            let entriesFetchRequest = NSFetchRequest<JournalEntry>(entityName: "JournalEntry")
            entriesFetchRequest.sortDescriptors = [NSSortDescriptor(keyPath: \JournalEntry.createdAt, ascending: false)]
            entriesFetchRequest.predicate = entriesPredicate
            
            _journalEntries = FetchRequest(fetchRequest: entriesFetchRequest)
            
            // User predicate for test user
            let userPredicate = NSPredicate(format: "id == %@", testUserId as CVarArg)
            let userFetchRequest = NSFetchRequest<User>(entityName: "User")
            userFetchRequest.sortDescriptors = [NSSortDescriptor(keyPath: \User.createdAt, ascending: true)]
            userFetchRequest.predicate = userPredicate
            
            _users = FetchRequest(fetchRequest: userFetchRequest)
            
            print("Debug: Using test user with ID: \(testUserId.uuidString)")
        } else {
            // Default predicates for normal use
            let entriesFetchRequest = NSFetchRequest<JournalEntry>(entityName: "JournalEntry")
            entriesFetchRequest.sortDescriptors = [NSSortDescriptor(keyPath: \JournalEntry.createdAt, ascending: false)]
            _journalEntries = FetchRequest(fetchRequest: entriesFetchRequest)
            
            let userFetchRequest = NSFetchRequest<User>(entityName: "User")
            userFetchRequest.sortDescriptors = [NSSortDescriptor(keyPath: \User.createdAt, ascending: true)]
            userFetchRequest.predicate = NSPredicate(format: "ANY tangle.conversations.isWithOwnTangle == YES")
            _users = FetchRequest(fetchRequest: userFetchRequest)
        }
    }
    
    var body: some View {
        Group {
            if !isAuthenticated {
                // Show authentication view if user is not authenticated
                AuthenticationView(isAuthenticated: $isAuthenticated, firebaseAuth: firebaseAuth)
            } else {
                // Show main app view if user is authenticated
                mainAppView
            }
        }
        .colorScheme(.light) // Force light mode for consistent appearance
        .onAppear {
            // Sync local auth state with Firebase Auth
            isAuthenticated = firebaseAuth.isAuthenticated
            
            // Set up sync notification listeners for admin deletions
            setupSyncNotificationListeners()
            
            // Set up invite code processing
            setupInviteCodeProcessing()
        }
        .onChange(of: firebaseAuth.isAuthenticated) { _, newValue in
            isAuthenticated = newValue
            if newValue {
                // Clean up duplicate users first
                cleanupDuplicateUsers()
                // Clean up duplicate permissions
                cleanupDuplicatePermissions()
                // Clean up all placeholder users immediately
                performImmediatePlaceholderCleanup()
                // User just authenticated, ensure user entity exists
                ensureUserExists()
                // Also ensure we have journal prompts
                ensureJournalPromptsExist()
                // Check for test user selection
                checkForTestUserSelection()
                
                // Sync user data from Firestore to Core Data
                Task {
                    // Sync journal entries from Firestore (for new device login)
                    if let firebaseUID = firebaseAuth.currentUserUID {
                        do {
                            try await firestoreService.syncJournalEntriesToLocal(for: firebaseUID, context: viewContext)
                        } catch {
                            print("❌ Error syncing journal entries from Firestore: \(error)")
                        }
                        
                        // Sync insights from Firestore (for new device login)
                        do {
                            try await firestoreService.syncInsightsToLocal(for: firebaseUID)
                        } catch {
                            print("❌ Error syncing insights from Firestore: \(error)")
                        }
                    }
                    
                    // Sync permissions from Firestore to Core Data
                    await syncPermissionsFromFirestore()
                }
                
                // Start periodic sync to detect admin deletions
                startPeriodicSync()
                // Start periodic sync for prompts
                startPromptSync()
                // Start periodic permission sync to detect revoked access
                startPermissionSync()
                // Clean up expired invitation tokens
                cleanupExpiredTokens()
                
                // Fix existing permissions that might have isActive = false
                fixExistingPermissions()
            }
        }
        .onChange(of: isAuthenticated) { _, newValue in
            if newValue {
                // User just authenticated, ensure user entity exists
                ensureUserExists()
                // Also ensure we have journal prompts
                ensureJournalPromptsExist()
                // Check for test user selection
                checkForTestUserSelection()
                
                // Check if we need to ask for the user's name
                if UserDefaults.standard.bool(forKey: "needsNameInput") {
                    showNamePrompt = true
                }
            }
        }
        .alert("What's your name?", isPresented: $showNamePrompt) {
            TextField("Your name", text: $userNameInput)
            
            Button("Cancel", role: .cancel) {
                // If user cancels, they'll keep the default name
                UserDefaults.standard.removeObject(forKey: "needsNameInput")
            }
            
            Button("Save") {
                if !userNameInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    updateCurrentUserName(userNameInput)
                }
                UserDefaults.standard.removeObject(forKey: "needsNameInput")
            }
        } message: {
            Text("Please enter your name to personalize your experience.")
        }
    }
    
    // Check for existing Apple Sign In
    private func checkExistingAppleSignIn() {
        if let userIdentifier = UserDefaults.standard.string(forKey: "appleUserIdentifier") {
            // Use Apple's API to verify the credential state
            let appleIDProvider = ASAuthorizationAppleIDProvider()
            appleIDProvider.getCredentialState(forUserID: userIdentifier) { credentialState, error in
                DispatchQueue.main.async {
                    switch credentialState {
                    case .authorized:
                        // User is still authorized, auto-login
                        self.isAuthenticated = true
                    case .revoked, .notFound:
                        // Credential revoked or not found, require sign in again
                        UserDefaults.standard.removeObject(forKey: "appleUserIdentifier")
                        self.isAuthenticated = false
                    default:
                        // Any other state
                        self.isAuthenticated = false
                    }
                }
            }
        }
    }
    
    // Check if a test user is selected and update fetch requests if needed
    private func checkForTestUserSelection() {
        if let testUserIdString = UserDefaults.standard.string(forKey: "currentTestUserId"),
           let testUserId = UUID(uuidString: testUserIdString),
           testUserId != currentTestUserId {
            // Update current test user ID
            currentTestUserId = testUserId
            
            // Update journal entries predicate
            journalEntries.nsPredicate = NSPredicate(format: "user.id == %@", testUserId as CVarArg)
            
            // Update users predicate
            users.nsPredicate = NSPredicate(format: "id == %@", testUserId as CVarArg)
            
            print("Debug: Switched to test user with ID: \(testUserId.uuidString)")
            
            // Force UI refresh
            reloadCurrentView()
        } else if currentTestUserId != nil && UserDefaults.standard.string(forKey: "currentTestUserId") == nil {
            // Test user selection was cleared
            currentTestUserId = nil
            
            // Reset to default predicates
            journalEntries.nsPredicate = nil
            users.nsPredicate = NSPredicate(format: "ANY tangle.conversations.isWithOwnTangle == YES")
            
            print("Debug: Switched back to default user")
            
            // Force UI refresh
            reloadCurrentView()
        }
    }
    
    // Force reload current view after switching users
    private func reloadCurrentView() {
        // Reset expanded journal entry
        expandedID = nil
        
        // Clear any selected entry
        selectedEntry = nil
        
        // Clear search
        journalSearchText = ""
        tanglesSearchText = ""
        
        // Reset states that might contain cached data
        showEmptyStates = false
        
        // This is a hack to force SwiftUI to reload views
        let tempView = currentView
        currentView = ""
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            currentView = tempView
        }
    }
    
    // Sync permissions from Firestore to Core Data
    private func syncPermissionsFromFirestore() async {
        guard let firebaseUID = firebaseAuth.currentUserUID else {
            print("⚠️ No Firebase UID available for permission sync")
            return
        }
        
        print("🔄 Starting permission sync from Firestore...")
        
            do {
                try await firestoreService.syncPermissionsToLocal(for: firebaseUID, context: viewContext)
                
                // After sync completes, trigger UI refresh
                await MainActor.run {
                // Post both sharing and deletion notifications to ensure all UI components refresh
                    NotificationCenter.default.post(
                        name: NSNotification.Name("TangleSharingCompleted"),
                        object: nil
                    )
                NotificationCenter.default.post(
                    name: NSNotification.Name("TanglePermissionDeleted"),
                        object: nil
                    )
                    print("✅ Permission sync completed and UI refresh triggered")
                }
            } catch {
                print("❌ Error syncing permissions from Firestore: \(error)")
            }
    }
    
    private func cleanupExpiredTokens() {
        Task {
            do {
                try await firestoreService.cleanupExpiredInvitations()
                print("✅ Cleaned up expired invitation tokens")
            } catch {
                print("❌ Error cleaning up expired tokens: \(error)")
            }
        }
    }
    
    private func fixExistingPermissions() {
        // Fix any existing permissions that might have isActive = false due to migration
        let fetchRequest: NSFetchRequest<TanglePermission> = TanglePermission.fetchRequest()
        fetchRequest.predicate = NSPredicate(format: "isActive == NO OR isActive == nil")
        
        do {
            let inactivePermissions = try viewContext.fetch(fetchRequest)
            if !inactivePermissions.isEmpty {
                print("🔧 Found \(inactivePermissions.count) permissions with isActive = false, fixing...")
                
                for permission in inactivePermissions {
                    permission.isActive = true
                }
                
                try viewContext.save()
                print("✅ Fixed \(inactivePermissions.count) permissions to be active")
            }
        } catch {
            print("❌ Error fixing existing permissions: \(error)")
        }
    }
    
    // Ensure that a User entity exists when the user logs in
    private func ensureUserExists() {
        // Get the current Firebase UID
        let currentFirebaseUID = firebaseAuth.currentUserUID
        
        if users.isEmpty {
            let user = User(context: viewContext)
            user.id = UUID()
            user.name = "User"
            user.createdAt = Date()
            user.status = "active"
            user.appleID = currentFirebaseUID  // Set Firebase UID
            
            // Create a Tangle for the user
            let tangle = Tangle(context: viewContext)
            tangle.id = UUID()
            tangle.lastUpdated = Date()
            
            // Link the Tangle to the User
            tangle.user = user
            user.tangle = tangle
            
            // Create a conversation with the user's own Tangle
            let conversation = TangleConversation(context: viewContext)
            conversation.id = UUID()
            conversation.isWithOwnTangle = true
            conversation.lastUpdated = Date()
            conversation.user = user
            conversation.tangle = tangle
            
            do {
                try viewContext.save()
                print("Created default user with Firebase UID, tangle, and conversation")
            } catch {
                print("Error creating default user: \(error)")
            }
        } else if let user = users.first, user.tangle == nil {
            // User exists but doesn't have a Tangle yet
            let tangle = Tangle(context: viewContext)
            tangle.id = UUID()
            tangle.lastUpdated = Date()
            
            // Link the Tangle to the User
            tangle.user = user
            user.tangle = tangle
            
            // Create a conversation with the user's own Tangle
            let conversation = TangleConversation(context: viewContext)
            conversation.id = UUID()
            conversation.isWithOwnTangle = true
            conversation.lastUpdated = Date()
            conversation.user = user
            conversation.tangle = tangle
            
            do {
                try viewContext.save()
                print("Created tangle and conversation for existing user")
            } catch {
                print("Error creating tangle for existing user: \(error)")
            }
        } else if let user = users.first {
            // User exists - ensure they have Firebase UID set
            if user.appleID == nil || user.appleID?.isEmpty == true {
                user.appleID = currentFirebaseUID
                
                do {
                    try viewContext.save()
                    print("Updated existing user with Firebase UID: \(currentFirebaseUID ?? "nil")")
                } catch {
                    print("Error updating existing user with Firebase UID: \(error)")
                }
            }
        }
    }
    
    // Create initial JournalPrompts if none exist
    private func ensureJournalPromptsExist() {
        // Check if we have any prompts
        let fetchRequest: NSFetchRequest<JournalPrompt> = JournalPrompt.fetchRequest()
        
        do {
            let count = try viewContext.count(for: fetchRequest)
            if count == 0 {
                // Sync prompts from Firestore
                Task {
                    do {
                        try await firestoreService.syncJournalPromptsToLocal(context: viewContext)
                    } catch {
                        print("Failed to sync prompts from Firestore, creating fallback prompts: \(error)")
                        // Fallback to hardcoded prompts if Firestore fails
                        await MainActor.run {
                            createFallbackJournalPrompts()
                        }
                    }
                }
            }
        } catch {
            print("Error checking for existing prompts: \(error)")
            createFallbackJournalPrompts()
        }
    }
    
    // Create a set of initial journal prompts
    private func createInitialJournalPrompts() {
        // Sample prompts with categories
        let promptsData: [(text: String, category: String)] = [
            // Self-reflection prompts
            ("How many speeding tickets have you gotten in your life?", "Self-reflection"),
            ("Are you more of a creative or analytical type? Explain.", "Self-reflection"),
            ("Are you a cat or dog person?", "Self-reflection"),
            ("What is the hardest part of what you do for a living?", "Self-reflection"),
            
            // Deeper questions
            ("Do you think the image you have of yourself matches the image people see you as?", "Deep questions"),
            ("Are you lying to yourself about anything?", "Deep questions"),
            ("Have you ever told someone I love you but didn't mean it? If so, why?", "Deep questions"),
            
            // Relationship prompts
            ("What's the last thing you lied to your mother about?", "Relationships"),
            ("What's been the best compliment a stranger has ever given you?", "Relationships"),
            
            // Growth prompts
            ("What's something you need to forgive yourself for?", "Growth"),
            ("What's one habit you wish you could break, and one you wish you could build?", "Growth"),
            ("If your future self could send you a message, what would they want you to know?", "Growth"),
        ]
        
        // Create and save each prompt
        for (index, promptData) in promptsData.enumerated() {
            let prompt = JournalPrompt(context: viewContext)
            prompt.id = UUID()
            prompt.text = promptData.text
            prompt.category = promptData.category
            prompt.sortOrder = Int16(index)
            prompt.isActive = true
            prompt.createdAt = Date()
        }
        
        do {
            try viewContext.save()
            print("Created initial journal prompts")
        } catch {
            print("Error creating initial journal prompts: \(error)")
        }
    }
    
    // Create new entry with User relationship
    private func createNewEntry(title: String, content: String, prompt: JournalPrompt?) {
        // Validate that content is not empty
        let trimmedContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedContent.isEmpty else {
            print("Cannot create entry with empty content")
            return
        }
        
        let entry = JournalEntry(context: viewContext)
        entry.id = UUID()
        // For prompt-based entries, always use the prompt text as the title
        // For free-writing entries, use empty title
        if let prompt = prompt {
            entry.title = prompt.text ?? ""
        } else {
            entry.title = ""
        }
        entry.content = content
        let now = Date()
        entry.createdAt = now
        entry.updatedAt = now
        
        // Set the relationship to prompt
        entry.prompt = prompt
        
        // Link to current user if available
        if let currentUser = users.first {
            // Set bidirectional relationship
            entry.user = currentUser
            
            // Make sure we have a proper name
            if currentUser.name == "User" || currentUser.name == nil {
                currentUser.name = "Your Name"
            }
            
            // Print debug info
            print("Adding entry to user: \(currentUser.name ?? "Unknown") with id: \(currentUser.id?.uuidString ?? "nil")")
        }
        
        do {
            try viewContext.save()
            
            // Sync to Firestore if user is authenticated
            if firebaseAuth.isAuthenticated, let firebaseUID = firebaseAuth.currentUserUID {
                Task {
                    do {
                        try await firestoreService.saveJournalEntry(entry, for: firebaseUID)
                        print("Journal entry synced to Firestore successfully")
                    } catch {
                        print("Error syncing journal entry to Firestore: \(error)")
                    }
                }
            }
        } catch {
            print("Error creating new entry: \(error)")
        }
    }
    
    // Main app view extracted for clarity
    private var mainAppView: some View {
        ZStack {
            // Apply solid off-white background
            Color(red: 0.98, green: 0.97, blue: 0.96)
                .ignoresSafeArea()
            
            VStack {
                // Header with title and menu
                HStack {
                    Button(action: {
        withAnimation {
                            isMenuOpen.toggle()
                        }
                    }) {
                        HStack(spacing: 4) {
                            Text(currentView)
                                .font(.largeTitle)
                                .fontWeight(.bold)
                            
                            Image(systemName: "chevron.down")
                                .font(.body)
                                .fontWeight(.medium)
                                .rotationEffect(isMenuOpen ? Angle(degrees: 180) : Angle(degrees: 0))
                        }
                    }
                    .foregroundColor(.black)
                    .padding(.leading)
                    
                    Spacer()
                    
                    Button(action: {
                        withAnimation(.spring()) {
                            isSearching.toggle()
                            if !isSearching {
                                // Clear search when closing
                                journalSearchText = ""
                                tanglesSearchText = ""
                            }
                        }
                    }) {
                        Image(systemName: isSearching ? "xmark.circle.fill" : "magnifyingglass")
                            .font(.title2)
                            .foregroundColor(.blue)
                            .frame(width: 20, height: 20)
                            .padding(10)
                    }
                    .padding(.trailing, currentView == "Tangles" ? 4 : 4)
                    
                    if currentView == "Tangles" {
                        Button(action: {
                            generateInviteToken()
                        }) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.title2)
                                .foregroundColor(.blue)
                                .frame(width: 20, height: 20)
                                .padding(10)
                        }
                        .padding(.trailing, 16)
                        .disabled(isGeneratingInvite)
                    }
                    
                    if currentView == "Journal" {
                        Button(action: {
                            selectedEntry = nil // Clear any previously selected entry
                            isShowingEditor = true
                        }) {
                            Image(systemName: "plus")
                                .font(.title2)
                                .foregroundColor(.blue)
                                .frame(width: 20, height: 20)
                                .padding(10)
                        }
                        .padding(.trailing)
                    }
                }
                .padding(.top, 40)
                
                // Content based on selected view
                if currentView == "Journal" {
                    journalView
                } else if currentView == "Tangles" {
                    MessagesView(isSearching: $isSearching, tanglesSearchText: $tanglesSearchText, showEmptyState: false, firebaseUID: firebaseAuth.currentUserUID ?? "")
                }
            }
            
            // Overlay dropdown menu
            if isMenuOpen {
                ZStack(alignment: .topLeading) {
                    // Semi-transparent background overlay
                    Color.black.opacity(0.3)
                        .ignoresSafeArea()
                        .onTapGesture {
                            withAnimation {
                                isMenuOpen = false
                            }
                        }
                    
                    // Menu card
                    VStack(alignment: .leading, spacing: 16) {
                        Button(action: {
                            currentView = "Journal"
                            isMenuOpen = false
                        }) {
                            HStack {
                                Image(systemName: "book")
                                    .font(.title3)
                                    .foregroundColor(currentView == "Journal" ? .blue : .gray)
                                    .frame(width: 30)
                                Text("Journal")
                                    .font(.headline)
                                    .foregroundColor(currentView == "Journal" ? .black : .gray)
                            }
                        }
                        .padding(.vertical, 4)
                        
                        Button(action: {
                            currentView = "Tangles"
                            isMenuOpen = false
                        }) {
                            HStack {
                                Image(systemName: "bubble.left.and.bubble.right")
                                    .font(.title3)
                                    .foregroundColor(currentView == "Tangles" ? .blue : .gray)
                                    .frame(width: 30)
                                Text("Tangles")
                                    .font(.headline)
                                    .foregroundColor(currentView == "Tangles" ? .black : .gray)
                            }
                        }
                        .padding(.vertical, 4)
                        
                        Divider()
                        
                        Button(action: {
                            withAnimation {
                                isMenuOpen = false
                                isShowingProfile = true
                            }
                        }) {
                            HStack {
                                Image(systemName: "person.circle")
                                    .font(.title3)
                                    .foregroundColor(.gray)
                                    .frame(width: 30)
                                Text("Profile")
                                    .font(.headline)
                                    .foregroundColor(.gray)
                            }
                        }
                        .padding(.vertical, 4)
                        
                        // Sign Out Button (Debug)
                        #if DEBUG
                        Button(action: {
                            withAnimation {
                                isMenuOpen = false
                                do {
                                    try firebaseAuth.signOut()
                                    // Clear any local state
                                    UserDefaults.standard.removeObject(forKey: "appleUserIdentifier")
                                    UserDefaults.standard.removeObject(forKey: "currentUserEmail")
                                    UserDefaults.standard.removeObject(forKey: "currentTestUserId")
                                    // Trigger re-authentication
                                    isAuthenticated = false
                                } catch {
                                    print("Error signing out: \(error)")
                                }
                            }
                        }) {
                            HStack {
                                Image(systemName: "power")
                                    .font(.title3)
                                    .foregroundColor(.red)
                                    .frame(width: 30)
                                Text("Sign Out")
                                    .font(.headline)
                                    .foregroundColor(.red)
                            }
                        }
                        .padding(.vertical, 4)
                        #endif
                    }
                    .padding(.vertical, 16)
                    .padding(.horizontal, 20)
                    .background(
                        RoundedRectangle(cornerRadius: 16)
                            .fill(Color.white)
                            .shadow(color: Color.black.opacity(0.2), radius: 10)
                    )
                    .frame(maxWidth: 240, alignment: .leading)
                    .padding(.leading, 16)
                    .padding(.top, 95)
                    .transition(.opacity)
                }
                .zIndex(2)
            }
        }
        .colorScheme(.light)
        .sheet(isPresented: $isShowingEditor) {
            // Clear the selected entry when editor is dismissed
            selectedEntry = nil
        } content: {
            if let selectedEntry = selectedEntry {
                JournalEntryEditorView(
                    entry: selectedEntry,
                    currentUser: users.first,
                    onSave: { title, content, prompt in
                        saveEntry(selectedEntry, title: title, content: content, prompt: prompt)
                    }
                )
            } else {
                JournalEntryEditorView(
                    currentUser: users.first,
                    onSave: { title, content, prompt in
                        createNewEntry(title: title, content: content, prompt: prompt)
                    }
                )
            }
        }
        .sheet(isPresented: $isShowingProfile) {
            TangleProfileView(isOwnTangle: true, tangleName: "", showEmptyStates: false)
        }
        .alert("Delete Entry", isPresented: $showingDeleteAlert) {
            Button("Cancel", role: .cancel) {
                entryToDelete = nil
            }
            
            Button("Delete", role: .destructive) {
                confirmDeleteEntry()
            }
        } message: {
            Text("Are you sure you want to delete this journal entry? This action cannot be undone.")
        }
        .loadingOverlay(isLoading: isLoading, message: "Deleting entry...")
        .sheet(isPresented: $showingInviteSheet) {
            InviteSheetView(isPresented: $showingInviteSheet, inviteCode: $inviteCode, showingInviteSuccess: $showingInviteSuccess)
        }
    }
    
    // Generate invite token for sharing Tangle
    private func generateInviteToken() {
        guard let firebaseUID = firebaseAuth.currentUserUID else {
            print("❌ No Firebase UID available for invite token generation")
            return
        }
        
        isGeneratingInvite = true
        
        Task {
            do {
                print("=== GENERATING INVITE TOKEN ===")
                print("👤 Current user Firebase UID: \(firebaseUID)")
                
                let tokenId = try await firestoreService.createPendingInvitation(grantedBy: firebaseUID)
                
                await MainActor.run {
                    self.inviteCode = tokenId
                    self.isGeneratingInvite = false
                    
                    // Skip custom sheet - go directly to iOS share sheet
                    self.presentSystemShareSheet(with: tokenId)
                    print("✅ Generated secure invite token and opened system share sheet: \(tokenId)")
                }
                
            } catch {
                await MainActor.run {
                    self.isGeneratingInvite = false
                    print("❌ Error generating invite token: \(error)")
                    // Could show an error alert here
                }
            }
        }
        
        print("=== END INVITE TOKEN GENERATION ===")
    }
    
    // Present the iOS system share sheet directly
    private func presentSystemShareSheet(with tokenId: String) {
        let inviteText = """
        Join me on Tangle! 
        
        Tap this secure link to connect (expires in 24 hours):
        tangle://join/\(tokenId)
        
        If you don't have Tangle yet, let me know and I'll send you the TestFlight invite!
        """
        
        let activityVC = UIActivityViewController(
            activityItems: [inviteText],
            applicationActivities: nil
        )
        
        // Find the topmost view controller to present from
        if let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
           let window = windowScene.windows.first {
            
            var topController = window.rootViewController
            while let presentedViewController = topController?.presentedViewController {
                topController = presentedViewController
            }
            
            // Present the system share sheet directly
            topController?.present(activityVC, animated: true)
        }
    }
    
    // No longer need to load entries as FetchRequest handles it automatically
    
    // Save existing entry
    private func saveEntry(_ entry: JournalEntry, title: String, content: String, prompt: JournalPrompt?) {
        // Debug: Print what we received
        print("💾 SAVE ENTRY DEBUG:")
        print("  Received title: '\(title)'")
        print("  Received prompt: \(prompt?.text ?? "nil")")
        print("  Entry current title: '\(entry.title ?? "nil")'")
        print("  Entry current prompt: '\(entry.prompt?.text ?? "nil")'")
        
        // Validate that content is not empty
        let trimmedContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedContent.isEmpty else {
            print("Cannot save entry with empty content")
            return
        }
        
        // For prompt-based entries, always use the prompt text as the title
        // For free-writing entries, use empty title
        if let prompt = prompt {
            entry.title = prompt.text ?? ""
            print("  Setting title to prompt text: '\(prompt.text ?? "")'")
        } else {
            entry.title = ""
            print("  Setting title to empty (free writing)")
        }
        entry.content = content
        entry.updatedAt = Date()
        entry.prompt = prompt
        
        do {
            try viewContext.save()
            
            // Sync to Firestore if user is authenticated
            if firebaseAuth.isAuthenticated, let firebaseUID = firebaseAuth.currentUserUID {
                Task {
                    do {
                        try await firestoreService.saveJournalEntry(entry, for: firebaseUID)
                        print("Journal entry update synced to Firestore successfully")
                    } catch {
                        print("Error syncing journal entry update to Firestore: \(error)")
                    }
                }
            }
        } catch {
            print("Error saving edited entry: \(error)")
        }
    }
    
    // Journal view extracted as a computed property
    var journalView: some View {
        Group {
            if journalEntries.isEmpty {
                // Empty state with onboarding
                VStack {
                    Spacer()
                    
                    // Carousel and indicators in a single container
                    VStack(spacing: 0) {
                        // Onboarding carousel
                        TabView(selection: $currentOnboardingPage) {
                            // Slide 1: What is a Tangle
                            VStack(spacing: 10) {
                                                            Image(systemName: "hand.wave.fill")
                                .font(.system(size: 36))
                                .foregroundColor(.blue)
                                .padding(.bottom, 4)
                                
                                Text("Meet Your Tangle")
                                    .font(.headline)
                                    .foregroundColor(.primary)
                                
                                Text("Your Tangle is an AI-powered reflection of your thoughts and feelings, learning from your journal entries.")
                                    .font(.subheadline)
                                    .foregroundColor(.secondary)
                                    .multilineTextAlignment(.center)
                                    .padding(.horizontal, 40)
                            }
                            .padding(.vertical, 20)
                            .tag(0)
                            
                            // Slide 2: How Journaling Works
                            VStack(spacing: 10) {
                                Image(systemName: "pencil.and.outline")
                                    .font(.system(size: 36))
                                    .foregroundColor(.blue)
                                    .padding(.bottom, 4)
                                
                                Text("Thoughtful Prompts")
                                    .font(.headline)
                                    .foregroundColor(.primary)
                                
                                Text("Answer thoughtful prompts to express yourself, discover patterns, and gain deeper self-understanding.")
                                    .font(.subheadline)
                                    .foregroundColor(.secondary)
                                    .multilineTextAlignment(.center)
                                    .padding(.horizontal, 40)
                            }
                            .padding(.vertical, 20)
                            .tag(1)
                            
                            // Slide 3: Tangle Intelligence
                            VStack(spacing: 10) {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 36))
                                    .foregroundColor(.blue)
                                    .padding(.bottom, 4)
                                
                                Text("Growing Intelligence")
                                    .font(.headline)
                                    .foregroundColor(.primary)
                                
                                Text("The more you write, the smarter your Tangle becomes, learning your unique perspectives and values.")
                                    .font(.subheadline)
                                    .foregroundColor(.secondary)
                                    .multilineTextAlignment(.center)
                                    .padding(.horizontal, 40)
                            }
                            .padding(.vertical, 20)
                            .tag(2)
                            
                            // Slide 4: Chat with Your Tangle
                            VStack(spacing: 10) {
                                Image(systemName: "bubble.left.and.bubble.right.fill")
                                    .font(.system(size: 36))
                                    .foregroundColor(.blue)
                                    .padding(.bottom, 4)
                                
                                Text("Chat with Your Tangle")
                                    .font(.headline)
                                    .foregroundColor(.primary)
                                
                                Text("Chat with your Tangle to gain personal insights and explore your thoughts more deeply.")
                                    .font(.subheadline)
                                    .foregroundColor(.secondary)
                                    .multilineTextAlignment(.center)
                                    .padding(.horizontal, 40)
                            }
                            .padding(.vertical, 20)
                            .tag(3)
                            
                            // Slide 5: Connect with Others
                            VStack(spacing: 10) {
                                Image(systemName: "person.2.fill")
                                    .font(.system(size: 36))
                                    .foregroundColor(.blue)
                                    .padding(.bottom, 4)
                                
                                Text("Share and Connect")
                                    .font(.headline)
                                    .foregroundColor(.primary)
                                
                                Text("Share with friends and chat with their Tangles to understand different perspectives.")
                                    .font(.subheadline)
                                    .foregroundColor(.secondary)
                                    .multilineTextAlignment(.center)
                                    .padding(.horizontal, 40)
                            }
                            .padding(.vertical, 20)
                            .tag(4)
                            
                            // New Slide 6: Privacy Focus
                            VStack(spacing: 10) {
                                Image(systemName: "lock.shield.fill")
                                    .font(.system(size: 36))
                                    .foregroundColor(.blue)
                                    .padding(.bottom, 4)
                                
                                Text("Your Privacy Matters")
                                    .font(.headline)
                                    .foregroundColor(.primary)
                                
                                Text("Your Tangle never reveals your journal entries, only its unique interpretation of who you are.")
                                    .font(.subheadline)
                                    .foregroundColor(.secondary)
                                    .multilineTextAlignment(.center)
                                    .padding(.horizontal, 40)
                            }
                            .padding(.vertical, 20)
                            .tag(5)
                            
                            // Slide 7: Get Started (previously Slide 6)
                            VStack(spacing: 10) {
                                Image(systemName: "arrow.up.circle")
                                    .font(.system(size: 36))
                                    .foregroundColor(.blue)
                                    .padding(.bottom, 4)
                                
                                Text("Ready to Begin?")
                                    .font(.headline)
                                    .foregroundColor(.primary)
                                
                                Text("Tap the plus button to create your first journal entry.")
                                    .font(.subheadline)
                                    .foregroundColor(.secondary)
                                    .multilineTextAlignment(.center)
                                    .padding(.horizontal, 40)
                            }
                            .padding(.vertical, 20)
                            .tag(6)
                        }
                        #if os(iOS)
                        .tabViewStyle(.page(indexDisplayMode: .never))
                        #else
                        .tabViewStyle(.automatic)
                        #endif
                        .frame(height: 200)
                        .padding(.horizontal, 20)
                        .onChange(of: currentOnboardingPage) { oldValue, newPage in
                            // Trigger relevant permission requests when leaving the relevant pages
                            
                            // Notification permission when leaving the Chat slide
                            if oldValue == 3 && newPage == 4 && !hasRequestedNotifications {
                                requestNotificationPermission()
                                hasRequestedNotifications = true
                            }
                            
                            // Contacts permission when leaving the Share and Connect slide
                            if oldValue == 4 && newPage == 5 && !hasRequestedContacts {
                                requestContactsPermission()
                                hasRequestedContacts = true
                            }
                        }
                        
                        // Custom page indicator
                        HStack(spacing: 8) {
                            ForEach(0..<7) { index in
                                Circle()
                                    .fill(currentOnboardingPage == index ? Color.blue : Color.gray.opacity(0.5))
                                    .frame(width: 8, height: 8)
                            }
                        }
                        .padding(.top, 20)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 80) // Offset upward to compensate for visual center
                    
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 0) {
                    // Search bar - only visible when searching
                    if isSearching {
                        HStack {
                            Image(systemName: "magnifyingglass")
                                .foregroundColor(.gray)
                            
                            TextField("Search journal entries", text: $journalSearchText)
                                .font(.system(size: 17))
                            
                            if !journalSearchText.isEmpty {
                                Button(action: {
                                    journalSearchText = ""
                                }) {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundColor(.gray)
                                }
                            }
                        }
                        .padding(10)
                        .background(Color.gray.opacity(0.1))
                        .cornerRadius(10)
                        .padding(.horizontal)
                        .padding(.vertical, 8)
                    }
                    
                    // Journal entries list
                    ScrollView {
                        LazyVStack {
                            ForEach(filteredJournalEntries) { entry in
                                JournalEntryCard(
                                    entry: entry,
                                    expandedID: $expandedID,
                                    onEdit: { entry in
                                        // Handle edit action
                                        handleEditEntry(entry)
                                    },
                                    onDelete: { entry in
                                        // Handle delete action
                                        handleDeleteEntry(entry)
                                    }
                                )
                            }
                        }
                    }
                    
                    // Empty search results
                    if isSearching && journalSearchText.count > 0 && filteredJournalEntries.isEmpty {
                        VStack(spacing: 16) {
                            Image(systemName: "doc.text.magnifyingglass")
                                .font(.system(size: 48))
                                .foregroundColor(.gray)
                            
                            Text("No entries found")
                                .font(.headline)
                                .foregroundColor(.gray)
                            
                            Text("Try a different search term")
                                .font(.subheadline)
                                .foregroundColor(.gray)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 60)
                    }
                }
            }
        }
    }
    
    // Filtered journal entries based on search text
    var filteredJournalEntries: [JournalEntry] {
        if journalSearchText.isEmpty {
            return Array(journalEntries)
        } else {
            return journalEntries.filter { entry in
                // Search in both title and content
                let titleMatch = entry.title?.lowercased().contains(journalSearchText.lowercased()) ?? false
                let contentMatch = entry.content?.lowercased().contains(journalSearchText.lowercased()) ?? false
                return titleMatch || contentMatch
            }
        }
    }
    
    // Update addNewEntry to use CoreData
    private func addNewEntry() {
        // This will be implemented with actual CoreData operations
        isShowingEditor = true
    }
    
    // Handler for edit action
    private func handleEditEntry(_ entry: JournalEntry) {
        selectedEntry = entry
        isShowingEditor = true
    }
    
    // Handler for delete action
    private func handleDeleteEntry(_ entry: JournalEntry) {
        entryToDelete = entry
        showingDeleteAlert = true
    }
    
    // Actually delete the entry after confirmation
    private func confirmDeleteEntry() {
        // Show loading state with appropriate message
        isLoading = true
        
        if let entry = entryToDelete {
            // Get the entry ID and user ID before deleting from CoreData
            let entryId = entry.id?.uuidString ?? ""
            let userId = firebaseAuth.currentUserUID ?? ""
            
            // Delete from CoreData first
            viewContext.delete(entry)
            
            // Save context
            do {
                try viewContext.save()
                
                // If CoreData deletion succeeds, also delete from Firestore
                if !entryId.isEmpty && !userId.isEmpty {
                    Task {
                        do {
                            try await firestoreService.deleteJournalEntry(entryId: entryId, for: userId)
                            print("Successfully deleted journal entry from Firestore")
                        } catch {
                            print("Error deleting journal entry from Firestore: \(error)")
                            // Note: We don't revert the CoreData deletion even if Firestore fails
                            // This prevents the app from getting stuck with unsynced data
                        }
                        
                        await MainActor.run {
                            isLoading = false
                        }
                    }
                } else {
                    isLoading = false
                }
            } catch {
                // Handle the error
                print("Error deleting entry from CoreData: \(error)")
                isLoading = false
            }
            
            entryToDelete = nil
        } else {
            // Hide loading state if no entry to delete
            isLoading = false
        }
    }
    
    // Example of how to simulate loading data
    private func simulateDataLoading() {
        isLoading = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            isLoading = false
        }
    }
    
    // MARK: - Permission Handling
    
    private func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound]) { success, error in
            if success {
                print("Notification permission granted")
            } else if let error = error {
                print("Error requesting notification permission: \(error.localizedDescription)")
            }
        }
    }
    
    private func requestContactsPermission() {
        let store = CNContactStore()
        store.requestAccess(for: .contacts) { granted, error in
            if granted {
                print("Contacts permission granted")
            } else if let error = error {
                print("Error requesting contacts permission: \(error.localizedDescription)")
            }
        }
    }
    
    // Add this method after the requestContactsPermission method
    
    // Update the current user's name
    private func updateCurrentUserName(_ newName: String) {
        if let user = users.first {
            user.name = newName
            
            do {
                try viewContext.save()
                print("Updated user name to: \(newName)")
            } catch {
                print("Error updating user name: \(error)")
            }
        }
    }
    
    // Set up notification listeners for Firestore sync deletions
    private func setupSyncNotificationListeners() {
        // Listen for journal entries deleted from Firestore
        NotificationCenter.default.addObserver(
            forName: NSNotification.Name("FirestoreJournalEntriesDeleted"),
            object: nil,
            queue: .main
        ) { notification in
            if let deletedIds = notification.object as? [UUID] {
                self.handleFirestoreJournalEntryDeletions(deletedIds)
            }
        }
        
        // Listen for tangle permissions deleted from Firestore
        NotificationCenter.default.addObserver(
            forName: NSNotification.Name("FirestoreTanglePermissionsDeleted"),
            object: nil,
            queue: .main
        ) { notification in
            if let deletedIds = notification.object as? [String] {
                self.handleFirestoreTanglePermissionDeletions(deletedIds)
            }
        }
        
        // Listen for messages deleted from Firestore
        NotificationCenter.default.addObserver(
            forName: NSNotification.Name("FirestoreMessagesDeleted"),
            object: nil,
            queue: .main
        ) { notification in
            if let data = notification.object as? [String: Any],
               let messageIds = data["messageIds"] as? [UUID],
               let userId = data["userId"] as? String,
               let tangleOwnerId = data["tangleOwnerId"] as? String {
                self.handleFirestoreMessageDeletions(messageIds, userId: userId, tangleOwnerId: tangleOwnerId)
            }
        }
    }
    
    // Handle journal entries deleted from Firestore by admin
    private func handleFirestoreJournalEntryDeletions(_ deletedIds: [UUID]) {
        print("Handling \(deletedIds.count) journal entries deleted from Firestore")
        
        // Perform CoreData operations on a background context to avoid UI conflicts
        let backgroundContext = PersistenceController.shared.container.newBackgroundContext()
        backgroundContext.perform {
            for entryId in deletedIds {
                // Find the entry in CoreData and delete it
                let fetchRequest: NSFetchRequest<JournalEntry> = JournalEntry.fetchRequest()
                fetchRequest.predicate = NSPredicate(format: "id == %@", entryId as CVarArg)
                
                do {
                    let entries = try backgroundContext.fetch(fetchRequest)
                    for entry in entries {
                        backgroundContext.delete(entry)
                        print("Deleted journal entry \(entryId) from CoreData (admin deletion)")
                    }
                    
                    if !entries.isEmpty {
                        try backgroundContext.save()
                    }
                } catch {
                    print("Error deleting journal entry from CoreData: \(error)")
                }
            }
        }
    }
    
    // Handle tangle permissions deleted from Firestore by admin
    private func handleFirestoreTanglePermissionDeletions(_ deletedIds: [String]) {
        print("Handling \(deletedIds.count) tangle permissions deleted from Firestore")
        
        // Perform CoreData operations on a background context to avoid UI conflicts
        let backgroundContext = PersistenceController.shared.container.newBackgroundContext()
        backgroundContext.perform {
            for permissionId in deletedIds {
                // Find the permission in CoreData and delete it
                let fetchRequest: NSFetchRequest<TanglePermission> = TanglePermission.fetchRequest()
                if let permissionUUID = UUID(uuidString: permissionId) {
                    fetchRequest.predicate = NSPredicate(format: "id == %@", permissionUUID as CVarArg)
                } else {
                    fetchRequest.predicate = NSPredicate(value: false) // Invalid UUID, no matches
                }
                
                do {
                    let permissions = try backgroundContext.fetch(fetchRequest)
                    for permission in permissions {
                        backgroundContext.delete(permission)
                        print("Deleted tangle permission \(permissionId) from CoreData (admin deletion)")
                    }
                    
                    if !permissions.isEmpty {
                        try backgroundContext.save()
                    }
                } catch {
                    print("Error deleting tangle permission from CoreData: \(error)")
                }
            }
        }
    }
    
    // Handle messages deleted from Firestore by admin
    private func handleFirestoreMessageDeletions(_ deletedIds: [UUID], userId: String, tangleOwnerId: String) {
        print("Handling \(deletedIds.count) messages deleted from Firestore")
        
        // Perform CoreData operations on a background context to avoid UI conflicts
        let backgroundContext = PersistenceController.shared.container.newBackgroundContext()
        backgroundContext.perform {
            for messageId in deletedIds {
                // Find the message in CoreData and delete it
                let fetchRequest: NSFetchRequest<Message> = Message.fetchRequest()
                fetchRequest.predicate = NSPredicate(format: "id == %@", messageId as CVarArg)
                
                do {
                    let messages = try backgroundContext.fetch(fetchRequest)
                    for message in messages {
                        backgroundContext.delete(message)
                        print("Deleted message \(messageId) from CoreData (admin deletion)")
                    }
                    
                    if !messages.isEmpty {
                        try backgroundContext.save()
                    }
                } catch {
                    print("Error deleting message from CoreData: \(error)")
                }
            }
        }
    }
    
    // Start periodic sync to detect admin deletions from Firestore
    private func startPeriodicSync() {
        // DISABLED: Admin deletions are edge cases, not needed for normal users
        // Run sync check every 30 seconds when app is active
        // Timer.scheduledTimer(withTimeInterval: 30.0, repeats: true) { _ in
        //     Task {
        //         await self.performSyncCheck()
        //     }
        // }
        
        // DISABLED: This sync was causing messages to disappear in chat views
        // Listen for app becoming active to sync once
        // NotificationCenter.default.addObserver(
        //     forName: UIApplication.didBecomeActiveNotification,
        //     object: nil,
        //     queue: .main
        // ) { _ in
        //     Task {
        //         await self.performSyncCheck()
        //     }
        // }
        
        print("✅ Periodic sync disabled to prevent interference with chat views")
    }
    
    // Perform sync check to detect admin deletions
    private func performSyncCheck() async {
        guard let userId = firebaseAuth.currentUserUID else {
            print("No authenticated user for sync check")
            return
        }
        
        print("Performing sync check for admin deletions...")
        
        // Use background context for all CoreData operations
        let backgroundContext = PersistenceController.shared.container.newBackgroundContext()
        
        await backgroundContext.perform {
            do {
                // Sync journal entries
                let journalRequest: NSFetchRequest<JournalEntry> = JournalEntry.fetchRequest()
                let journalEntries = try backgroundContext.fetch(journalRequest)
                let coreDataEntryIds = journalEntries.compactMap { $0.id }
                
                Task {
                    try await firestoreService.syncJournalEntries(for: userId, with: coreDataEntryIds)
                }
                
                // Sync tangle permissions
                let fetchRequest: NSFetchRequest<TanglePermission> = TanglePermission.fetchRequest()
                let allPermissions = try backgroundContext.fetch(fetchRequest)
                let coreDataPermissionIds = allPermissions.compactMap { $0.id?.uuidString }
                
                Task {
                    try await firestoreService.syncTanglePermissions(for: userId, with: coreDataPermissionIds)
                }
                
                // Sync messages for all conversations
                let conversationRequest: NSFetchRequest<TangleConversation> = TangleConversation.fetchRequest()
                let allConversations = try backgroundContext.fetch(conversationRequest)
                
                for conversation in allConversations {
                    let messageRequest: NSFetchRequest<Message> = Message.fetchRequest()
                    messageRequest.predicate = NSPredicate(format: "conversation == %@", conversation)
                    let conversationMessages = try backgroundContext.fetch(messageRequest)
                    let coreDataMessageIds = conversationMessages.compactMap { $0.id }
                    
                    // Skip if no messages in this conversation
                    if coreDataMessageIds.isEmpty { continue }
                    
                    // Determine the correct userId and tangleOwnerId based on conversation type
                    let messageUserId: String
                    let messageTangleOwnerId: String
                    
                    print("DEBUG: Conversation isWithOwnTangle: \(conversation.isWithOwnTangle)")
                    print("DEBUG: Conversation tangle owner ID: \(conversation.tangle?.user?.id?.uuidString ?? "nil")")
                    print("DEBUG: Current userId: \(userId)")
                    print("DEBUG: CoreData message IDs: \(coreDataMessageIds)")
                    
                    if conversation.isWithOwnTangle {
                        // For own tangle conversations: both user and tangle owner are the current Firebase user
                        messageUserId = userId
                        messageTangleOwnerId = userId  // Use Firebase UID, not CoreData UUID
                        print("DEBUG: Own tangle - using userId=\(messageUserId), tangleOwnerId=\(messageTangleOwnerId)")
                    } else {
                        // For shared tangle conversations: current user talks to someone else's tangle
                        // We need to get the Firebase UID of the tangle owner, not their CoreData UUID
                        guard conversation.tangle?.user != nil else { continue }
                        
                        // We need to find the Firebase UID for this CoreData user
                        // For now, we'll skip shared tangle sync until we can properly map CoreData users to Firebase UIDs
                        print("DEBUG: Shared tangle - skipping sync (need Firebase UID mapping)")
                        continue
                    }
                    
                    print("DEBUG: About to sync messages with path users/\(messageTangleOwnerId)/tangles/\(messageUserId)/messages")
                    
                    Task {
                        try await firestoreService.syncMessages(
                            for: messageUserId,
                            tangleOwnerId: messageTangleOwnerId,
                            with: coreDataMessageIds
                        )
                    }
                }
                
                print("Sync check completed successfully")
            } catch {
                print("Error during sync check: \(error)")
            }
        }
    }
    
    // Periodically sync prompts from Firestore
    private func startPromptSync() {
        // DISABLED: We can sync prompts when user opens journal creation instead
        // Sync prompts every 5 minutes when app is active
        // Timer.scheduledTimer(withTimeInterval: 300.0, repeats: true) { _ in
        //     Task {
        //         await self.syncPromptsFromFirestore()
        //     }
        // }
        
        // Perform an initial sync on app launch only
        Task {
            await syncPromptsFromFirestore()
        }
        
        print("✅ Periodic prompt sync disabled - will sync only on app launch and when creating journal entries")
    }
    
    // Periodically sync permissions from Firestore to detect revoked access
    private func startPermissionSync() {
        // DISABLED: Permission sync already happens when opening shared tangle chats
        // Sync permissions every 10 minutes when app is active (reduced from 2 minutes)
        // Timer.scheduledTimer(withTimeInterval: 600.0, repeats: true) { _ in
        //     Task {
        //         await self.syncPermissionsFromFirestore()
        //     }
        // }
        
        // DISABLED: This was causing unnecessary syncs that could interfere with chat views
        // Listen for app becoming active to immediately check for permission changes
        // NotificationCenter.default.addObserver(
        //     forName: UIApplication.didBecomeActiveNotification,
        //     object: nil,
        //     queue: .main
        // ) { _ in
        // Task {
        //         await self.syncPermissionsFromFirestore()
        //     }
        // }
        
        print("✅ Aggressive permission sync disabled - will sync only when opening specific views")
    }
    
    private func syncPromptsFromFirestore() async {
        // Use background context for prompt synchronization
        let backgroundContext = PersistenceController.shared.container.newBackgroundContext()
        
        do {
            try await firestoreService.syncJournalPromptsToLocal(context: backgroundContext)
        } catch {
            print("Failed to sync prompts from Firestore: \(error)")
        }
    }
    
    // Create a set of fallback journal prompts (used when Firestore sync fails)
    private func createFallbackJournalPrompts() {
        // Sample prompts with categories
        let promptsData: [(text: String, category: String)] = [
            // Self-reflection prompts
            ("How many speeding tickets have you gotten in your life?", "Self-reflection"),
            ("Are you more of a creative or analytical type? Explain.", "Self-reflection"),
            ("Are you a cat or dog person?", "Self-reflection"),
            ("What is the hardest part of what you do for a living?", "Self-reflection"),
            
            // Deeper questions
            ("Do you think the image you have of yourself matches the image people see you as?", "Deep questions"),
            ("Are you lying to yourself about anything?", "Deep questions"),
            ("Have you ever told someone I love you but didn't mean it? If so, why?", "Deep questions"),
            
            // Relationship prompts
            ("What's the last thing you lied to your mother about?", "Relationships"),
            ("What's been the best compliment a stranger has ever given you?", "Relationships"),
            
            // Growth prompts
            ("What's something you need to forgive yourself for?", "Growth"),
            ("What's one habit you wish you could break, and one you wish you could build?", "Growth"),
            ("If your future self could send you a message, what would they want you to know?", "Growth"),
        ]
        
        // Create and save each prompt
        for (index, promptData) in promptsData.enumerated() {
            let prompt = JournalPrompt(context: viewContext)
            prompt.id = UUID()
            prompt.text = promptData.text
            prompt.category = promptData.category
            prompt.sortOrder = Int16(index)
            prompt.isActive = true
            prompt.createdAt = Date()
        }
        
        do {
            try viewContext.save()
            print("Created fallback journal prompts")
        } catch {
            print("Error creating fallback journal prompts: \(error)")
        }
    }
    
    // MARK: - Invite Code Processing
    
    private func setupInviteCodeProcessing() {
        print("🔧 Setting up invite code processing notification observer")
        
        // Listen for invite code processing notifications from the app delegate
        NotificationCenter.default.addObserver(
            forName: NSNotification.Name("ProcessInviteCode"),
            object: nil,
            queue: .main
        ) { notification in
            print("📨 Received ProcessInviteCode notification")
            
            if let userInfo = notification.userInfo,
               let inviteCode = userInfo["inviteCode"] as? String {
                print("📝 Extracted invite code from notification: \(inviteCode)")
                self.processInviteCode(inviteCode)
            } else {
                print("❌ Failed to extract invite code from notification userInfo: \(notification.userInfo ?? [:])")
            }
        }
        
        print("✅ Invite code processing observer set up successfully")
    }
    
    
    private func processInviteCode(_ inviteCode: String) {
        print("=== PROCESSING INVITE TOKEN ===")
        print("📝 Invite token received: '\(inviteCode)'")
        print("✅ User authenticated: \(isAuthenticated)")
        
        // Only process if user is authenticated
        guard isAuthenticated else {
            print("❌ User not authenticated, cannot process invite token")
            return
        }
        
        guard let currentUserFirebaseUID = firebaseAuth.currentUserUID else {
            print("❌ No Firebase UID available for current user")
            return
        }
        
        print("🔥 Current user Firebase UID: '\(currentUserFirebaseUID)'")
        
        Task {
            do {
                // Validate and consume the pending invitation token
                print("🔍 Validating and consuming invite token...")
                let grantedByUID = try await firestoreService.validateAndConsumePendingInvitation(
                    tokenId: inviteCode,
                    usedBy: currentUserFirebaseUID
                )
                
                guard let ownerUID = grantedByUID else {
                    print("❌ Invalid, expired, or already used invite token")
                    await MainActor.run {
                        showConnectionError("This invite link is invalid, expired, or has already been used.")
                    }
                    return
                }
                
                print("✅ Valid invite token from user: \(ownerUID)")
                
                                // Check if this specific directional permission already exists AND is active
                let activePermissionExists = try await firestoreService.checkPermissionExists(
                    currentUserFirebaseUID: currentUserFirebaseUID,
                    tangleOwnerFirebaseUID: ownerUID
                )
                
                if activePermissionExists {
                    print("⚠️ Active permission already exists: \(ownerUID) → \(currentUserFirebaseUID)")
                        await MainActor.run {
                        showConnectionError("You are already connected to this user's Tangle.")
                        }
                        return
                    }
                
                print("✅ Permission check passed - this is a new directional permission")
                    
                    // Create the permission in Firestore
                    print("🔗 Creating permission in Firestore...")
                    try await firestoreService.createTanglePermission(
                        from: ownerUID,
                        to: currentUserFirebaseUID
                    )
                    
                print("✅ Successfully created permission from invite token")
                    
                    // Create corresponding Core Data entities if needed
                    await MainActor.run {
                        self.createLocalPermissionIfNeeded(ownerUID: ownerUID, currentUID: currentUserFirebaseUID)
                        
                        // For NEW permission creation (not re-grants), we need a stronger refresh
                        // This is the only case where we use refreshAllObjects to ensure immediate UI update
                        print("🔄 NEW PERMISSION: Forcing Core Data refresh for immediate UI update")
                        self.viewContext.refreshAllObjects()
                        
                    // Post notification to refresh UI with a slight delay to ensure Core Data changes are processed
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                        NotificationCenter.default.post(
                            name: NSNotification.Name("TangleSharingCompleted"),
                            object: nil
                        )
                        print("🔔 Posted UI refresh notification")
                        
                        // Additional refresh specifically for new permissions to ensure UI updates
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                            self.viewContext.refreshAllObjects()
                            print("🔄 Additional refresh for new permission UI update")
                        }
                    }
                        
                        // Show success feedback
                        self.showConnectionSuccess("Successfully connected!")
                }
                
            } catch {
                print("❌ Error processing invite token: \(error)")
                await MainActor.run {
                    self.showConnectionError("Failed to process invite: \(error.localizedDescription)")
                }
            }
        }
        
        print("=== END INVITE TOKEN PROCESSING ===")
    }
    

    
    // Helper to create local Core Data entities for new connection
    private func createLocalPermissionIfNeeded(ownerUID: String, currentUID: String) {
        print("📱 Creating local Core Data entities for new connection")
        
        // First check if this permission already exists in Core Data
        let existingPermissionRequest: NSFetchRequest<TanglePermission> = TanglePermission.fetchRequest()
        
        do {
            // Find or create the granter user (owner of the shared Tangle)
            let granterUser = findOrCreateUser(firebaseUID: ownerUID, defaultName: "User (\(ownerUID.prefix(8)))")
            
            // Find the current user (grantee)
            let granteeUser = findOrCreateUser(firebaseUID: currentUID, defaultName: "Current User")
            
            // Check if permission already exists between these users
            existingPermissionRequest.predicate = NSPredicate(format: "grantedBy == %@ AND grantedTo == %@", granterUser, granteeUser)
            let existingPermissions = try viewContext.fetch(existingPermissionRequest)
            
            if let existingPermission = existingPermissions.first {
                // Reactivate existing permission instead of creating a new one
                existingPermission.isActive = true
                existingPermission.createdAt = Date() // Update timestamp for re-grant
                print("✅ Reactivated existing Core Data permission")
            } else {
                // Create new permission only if none exists
                let permission = TanglePermission(context: viewContext)
                permission.id = UUID()
                permission.createdAt = Date()
                permission.grantedBy = granterUser
                permission.grantedTo = granteeUser
                permission.tangle = granterUser.tangle
                permission.isActive = true
                print("✅ Created new Core Data permission")
            }
            
            // Save the context
            try viewContext.save()
            print("✅ Successfully saved Core Data permission changes")
            
            // Removed forced refresh to reduce excessive Core Data refreshing
            // viewContext.refreshAllObjects()
            
        } catch {
            print("❌ Error creating/updating Core Data permission: \(error)")
        }
    }
    
    // Helper to find or create a user by Firebase UID
    private func findOrCreateUser(firebaseUID: String, defaultName: String) -> User {
        // First, try to find existing user with this Firebase UID
        let fetchRequest: NSFetchRequest<User> = User.fetchRequest()
        fetchRequest.predicate = NSPredicate(format: "appleID == %@", firebaseUID)
        
        do {
            let existingUsers = try viewContext.fetch(fetchRequest)
            if let existingUser = existingUsers.first {
                print("✅ Found existing user for UID \(firebaseUID.prefix(8)): \(existingUser.name ?? "nil")")
                return existingUser
            }
        } catch {
            print("❌ Error fetching existing user: \(error)")
        }
        
        // If not found, create a new user
        print("🆕 Creating new user for Firebase UID: \(firebaseUID.prefix(8))")
        
        let newUser = User(context: viewContext)
        newUser.id = UUID()
        newUser.appleID = firebaseUID
        newUser.name = defaultName
        newUser.createdAt = Date()
        
        // Create a tangle for this user
        let tangle = Tangle(context: viewContext)
        tangle.id = UUID()
        tangle.lastUpdated = Date()
        tangle.user = newUser
        newUser.tangle = tangle
        
        // Try to get the actual name from Firestore
        Task {
            do {
                let db = Firestore.firestore()
                let userDoc = try await db.collection("users").document(firebaseUID).getDocument()
                
                if userDoc.exists, let userData = userDoc.data(), let firestoreName = userData["name"] as? String {
                    await MainActor.run {
                        newUser.name = firestoreName
                        try? viewContext.save()
                        print("✅ Updated user name from Firestore: \(firestoreName)")
                    }
                }
            } catch {
                print("⚠️ Could not fetch name from Firestore: \(error)")
            }
        }
        
        return newUser
    }
    
    // Helper to show connection success
    private func showConnectionSuccess(_ message: String) {
        if let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
           let window = windowScene.windows.first,
           let rootViewController = window.rootViewController {
            
            let alert = UIAlertController(
                title: "Connection Successful!",
                message: message,
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            rootViewController.present(alert, animated: true)
        }
    }
    
    // Helper to show connection error
    private func showConnectionError(_ message: String) {
        if let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
           let window = windowScene.windows.first,
           let rootViewController = window.rootViewController {
            
            let alert = UIAlertController(
                title: "Connection Failed",
                message: message,
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            rootViewController.present(alert, animated: true)
        }
    }
    
    // Helper to clean up duplicate users
    private func cleanupDuplicateUsers() {
        let fetchRequest: NSFetchRequest<User> = User.fetchRequest()
        
        do {
            let allUsers = try viewContext.fetch(fetchRequest)
            
            // Group users by name
            let usersByName = Dictionary(grouping: allUsers) { $0.name ?? "Unknown" }
            
            for (name, users) in usersByName {
                if users.count > 1 {
                    print("🧹 Found \(users.count) duplicate users with name: \(name)")
                    
                    // Keep the user with Firebase UID, delete the rest
                    let usersWithFirebaseUID = users.filter { $0.appleID != nil && !$0.appleID!.isEmpty }
                    let usersToDelete: [User]
                    
                    if let preferredUser = usersWithFirebaseUID.first {
                        // Keep the first user with Firebase UID, delete all others
                        usersToDelete = users.filter { $0 != preferredUser }
                        print("🎯 Keeping user with Firebase UID: \(preferredUser.appleID ?? "nil")")
                    } else {
                        // No users have Firebase UID, keep the first one, delete the rest
                        usersToDelete = Array(users.dropFirst())
                        print("⚠️ No users have Firebase UID, keeping first user")
                    }
                    
                    // Delete duplicate users and their related data
                    for user in usersToDelete {
                        print("🗑️ Deleting duplicate user: \(user.name ?? "Unknown") (ID: \(user.id?.uuidString ?? "nil"))")
                        
                        // Delete related conversations
                        if let conversations = user.conversations {
                            for conversation in conversations {
                                if let conv = conversation as? TangleConversation {
                                    viewContext.delete(conv)
                                }
                            }
                        }
                        
                        // Delete related tangle
                        if let tangle = user.tangle {
                            viewContext.delete(tangle)
                        }
                        
                        viewContext.delete(user)
                    }
                }
            }
            
            try viewContext.save()
            print("✅ Cleanup completed")
            
        } catch {
            print("❌ Error cleaning up duplicate users: \(error)")
        }
    }
    
    // Function to immediately clean up all placeholder users on app start
    private func performImmediatePlaceholderCleanup() {
        let fetchRequest: NSFetchRequest<User> = User.fetchRequest()
        
        do {
            let allUsers = try viewContext.fetch(fetchRequest)
            var deletedCount = 0
            
            print("🧹 IMMEDIATE CLEANUP: Checking \(allUsers.count) users for placeholders...")
            
            for user in allUsers {
                guard let name = user.name else { continue }
                
                // Check if this is a placeholder user (format: "User (xxxxx)")
                if name.hasPrefix("User (") && name.hasSuffix(")") {
                    print("🗑️ IMMEDIATE CLEANUP: Deleting placeholder user: '\(name)' (ID: \(user.id?.uuidString ?? "unknown"))")
                    
                    // Delete any permissions involving this placeholder user
                    let permissionsFetch: NSFetchRequest<TanglePermission> = TanglePermission.fetchRequest()
                    permissionsFetch.predicate = NSPredicate(format: "grantedBy == %@ OR grantedTo == %@", user, user)
                    
                    let permissions = try viewContext.fetch(permissionsFetch)
                    for permission in permissions {
                        print("🗑️ IMMEDIATE CLEANUP: Deleting permission involving placeholder: \(permission.id?.uuidString ?? "unknown")")
                        viewContext.delete(permission)
                    }
                    
                    // Delete any conversations involving this placeholder user
                    if let tangle = user.tangle {
                        let conversationsFetch: NSFetchRequest<TangleConversation> = TangleConversation.fetchRequest()
                        conversationsFetch.predicate = NSPredicate(format: "tangle == %@", tangle)
                        
                        let conversations = try viewContext.fetch(conversationsFetch)
                        for conversation in conversations {
                            print("🗑️ IMMEDIATE CLEANUP: Deleting conversation involving placeholder tangle")
                            viewContext.delete(conversation)
                        }
                    }
                    
                    // Delete the placeholder user (this will cascade delete the tangle)
                    viewContext.delete(user)
                    deletedCount += 1
                }
            }
            
            if deletedCount > 0 {
                try viewContext.save()
                print("✅ IMMEDIATE CLEANUP: Deleted \(deletedCount) placeholder users and all their associated data")
            } else {
                print("✅ IMMEDIATE CLEANUP: No placeholder users found")
            }
            
        } catch {
            print("❌ IMMEDIATE CLEANUP: Error cleaning up placeholder users: \(error)")
        }
    }
    
    // Clean up duplicate permissions and sync with Firestore active status
    private func cleanupDuplicatePermissions() {
        print("🧹 Cleaning up duplicate permissions...")
        
        let fetchRequest: NSFetchRequest<TanglePermission> = TanglePermission.fetchRequest()
        
        do {
            let allPermissions = try viewContext.fetch(fetchRequest)
            var seenPermissions = Set<String>()
            var duplicatesToDelete: [TanglePermission] = []
            
            for permission in allPermissions {
                // Create a unique key based on the users involved
                guard let grantedBy = permission.grantedBy?.appleID,
                      let grantedTo = permission.grantedTo?.appleID else {
                    // Delete permissions with missing Firebase UIDs
                    duplicatesToDelete.append(permission)
                    continue
                }
                
                let permissionKey = "\(grantedBy)->\(grantedTo)"
                
                if seenPermissions.contains(permissionKey) {
                    // This is a duplicate
                    duplicatesToDelete.append(permission)
                    print("🗑️ Found duplicate permission: \(grantedBy.prefix(8)) → \(grantedTo.prefix(8))")
                } else {
                    seenPermissions.insert(permissionKey)
                }
            }
            
            // Delete duplicates
            for duplicate in duplicatesToDelete {
                viewContext.delete(duplicate)
            }
            
            if !duplicatesToDelete.isEmpty {
                try viewContext.save()
                print("✅ Cleaned up \(duplicatesToDelete.count) duplicate permissions")
            } else {
                print("✅ No duplicate permissions found")
            }
            
            // After cleanup, sync with Firestore to remove any inactive permissions
            Task {
                await syncInactivePermissions()
            }
            
        } catch {
            print("❌ Error cleaning up duplicate permissions: \(error)")
        }
    }
    
    // Remove Core Data permissions that are inactive in Firestore
    private func syncInactivePermissions() async {
        guard let currentUserFirebaseUID = firebaseAuth.currentUserUID else {
            print("No Firebase UID for inactive permission sync")
            return
        }
        
        // This will only fetch active permissions from Firestore
        // Any Core Data permissions not in this list should be removed
        do {
            let activeFirestorePermissions = try await firestoreService.fetchTanglePermissions(for: currentUserFirebaseUID)
            let activeFirestoreIds = Set(activeFirestorePermissions.map { $0.id })
            
            await MainActor.run {
                let fetchRequest: NSFetchRequest<TanglePermission> = TanglePermission.fetchRequest()
                
                do {
                    let localPermissions = try viewContext.fetch(fetchRequest)
                    var inactivePermissions: [TanglePermission] = []
                    
                    for localPermission in localPermissions {
                        if let localId = localPermission.id?.uuidString,
                           !activeFirestoreIds.contains(localId) {
                            // This permission is not in the active Firestore list
                            inactivePermissions.append(localPermission)
                        }
                    }
                    
                    if !inactivePermissions.isEmpty {
                        print("🗑️ Removing \(inactivePermissions.count) inactive permissions from Core Data")
                        for permission in inactivePermissions {
                            viewContext.delete(permission)
                        }
                        try viewContext.save()
                    }
                    
                } catch {
                    print("❌ Error syncing inactive permissions: \(error)")
                }
            }
        } catch {
            print("❌ Error fetching active permissions from Firestore: \(error)")
        }
    }
}

// Logo component
struct LogoImage: View {
    var body: some View {
        Image("tangle")
            .resizable()
            .scaledToFit()
    }
}

// Journal entry editor view - updated to work with our wrapper
struct JournalEntryEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.managedObjectContext) private var viewContext
    
    // Optional entry to edit
    var entry: JournalEntry?
    var currentUser: User? // Add current user parameter
    var onSave: (String, String, JournalPrompt?) -> Void
    
    // Fetch all active prompts
    @FetchRequest(
        sortDescriptors: [NSSortDescriptor(keyPath: \JournalPrompt.sortOrder, ascending: true)],
        predicate: NSPredicate(format: "isActive == YES")
    )
    private var allPrompts: FetchedResults<JournalPrompt>
    
    // State for Firestore-based filtering
    @State private var answeredPromptIds: Set<String> = []
    @State private var answeredPromptTexts: Set<String> = []
    @State private var firestorePrompts: [FirestoreJournalPrompt] = []
    @State private var isLoadingAnsweredPrompts: Bool = true
    @StateObject private var firestoreService = FirestoreService()
    @StateObject private var firebaseAuth = FirebaseAuthService()
    
    // Computed property for available (unanswered) prompts
    private var availablePrompts: [JournalPrompt] {
        // If editing an existing entry, return all prompts (so they can change the prompt)
        if entry != nil {
            return Array(allPrompts)
        }
        
        // If still loading, return empty array to avoid showing incorrect prompts
        if isLoadingAnsweredPrompts {
            return []
        }
        
        // For new entries, filter out prompts that have been answered
        return allPrompts.filter { coreDataPrompt in
            guard let coreDataText = coreDataPrompt.text else {
                return true // If no text, include it to be safe
            }
            
            // SPECIFIC DEBUG: Check for the problematic prompt
            let isGratefulPrompt = coreDataText == "What's something you're grateful for today?"
            if isGratefulPrompt {
                print("🔍 FILTERING GRATEFUL PROMPT:")
                print("  CoreData text: '\(coreDataText)'")
                print("  Text in answered texts: \(answeredPromptTexts.contains(coreDataText))")
                
                if let firestorePrompt = firestorePrompts.first(where: { $0.text == coreDataText }) {
                    print("  Found matching Firestore prompt: \(firestorePrompt.id)")
                    print("  ID in answered IDs: \(answeredPromptIds.contains(firestorePrompt.id))")
                } else {
                    print("  No matching Firestore prompt found")
                }
            }
            
            // Check if this prompt has been answered by text matching (more reliable)
            if answeredPromptTexts.contains(coreDataText) {
                print("DEBUG: Filtering out answered prompt: \(coreDataText)")
                return false
            }
            
            // Also check by Firestore prompt ID if we can find a match
            if let firestorePrompt = firestorePrompts.first(where: { $0.text == coreDataText }),
               answeredPromptIds.contains(firestorePrompt.id) {
                print("DEBUG: Filtering out answered prompt by ID: \(coreDataText)")
                return false
            }
            
            if isGratefulPrompt {
                print("🔍 GRATEFUL PROMPT: Not filtered out - including in available prompts")
            }
            
            return true // Include this prompt as available
        }
    }
    
    // Currently selected prompt (if any)
    @State private var selectedPrompt: JournalPrompt?
    @State private var currentPromptIndex: Int = 0
    
    @State private var title: String = ""
    @State private var content: String = ""
    @FocusState private var isContentFocused: Bool
    
    init(entry: JournalEntry? = nil, currentUser: User? = nil, onSave: @escaping (String, String, JournalPrompt?) -> Void) {
        self.entry = entry
        self.currentUser = currentUser
        self.onSave = onSave
    }
    
    var body: some View {
        // Custom layout to better control spacing
        VStack(spacing: 0) {
            // Custom toolbar
            HStack {
                // Only show refresh button when creating new entries, not when editing
                if entry == nil {
                    Button(action: {
                        // Cycle to the next prompt if available
                        cycleToNextPrompt()
                    }) {
                        Image(systemName: "arrow.clockwise")
                            .font(.title2)
                            .foregroundColor(availablePrompts.isEmpty ? .gray : .blue)
                    }
                    .disabled(availablePrompts.isEmpty)
                } else {
                    // Empty spacer when editing to maintain layout balance
                    Spacer()
                        .frame(width: 20, height: 20)
                }
                
                Spacer()
                
                Text(formattedDate())
                    .font(.headline)
                    .foregroundColor(.black)
                
                Spacer()
                
                Button("Save") {
                    // For editing mode, preserve the original prompt relationship
                    let promptToSave = entry?.prompt ?? selectedPrompt
                    
                    // Debug: Print what we're saving
                    print("🔍 SAVE DEBUG:")
                    print("  Title: '\(title)'")
                    print("  Content length: \(content.count)")
                    print("  Selected prompt: \(selectedPrompt?.text ?? "nil")")
                    print("  Original entry prompt: \(entry?.prompt?.text ?? "nil")")
                    print("  Prompt to save: \(promptToSave?.text ?? "nil")")
                    print("  Entry being edited: \(entry?.id?.uuidString ?? "new entry")")
                    
                    // Save before dismissing
                    onSave(title, content, promptToSave)
                    dismiss()
                }
                .foregroundColor(.blue)
                .font(.headline)
                .disabled(content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .opacity(content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.5 : 1.0)
            }
            .padding(.horizontal)
            .padding(.top, 16)
            .padding(.bottom, 12)
            
            // Content area with minimal spacing
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(.title2)
                    .fontWeight(.bold)
                    .foregroundColor(.black)
                    .padding(.horizontal)
                    .padding(.top, 12)
                    .padding(.bottom, 4)
                
                Divider()
                    .padding(.horizontal)
                    .padding(.top, 6)
                
                ZStack(alignment: .topLeading) {
                    TextEditor(text: $content)
                        .foregroundColor(.black)
                        .scrollContentBackground(.hidden)
                        .background(Color(red: 0.98, green: 0.97, blue: 0.96))
                        .focused($isContentFocused)
                        .padding([.horizontal])
                    
                    if content.isEmpty && !isContentFocused {
                        Text("Start writing...")
                            .foregroundColor(.gray) // More visible on light background
                            .padding(.top, 8)
                            .padding(.leading, 20)
                            .allowsHitTesting(false)
                    }
                }
                .padding(.top, 8)
            }
            
            Spacer()
        }
        .background(Color(red: 0.98, green: 0.97, blue: 0.96))
        .ignoresSafeArea(edges: .bottom)
        .onAppear {
            // Sync prompts when opening journal creation (for new entries only)
            if entry == nil {
                Task {
                    await syncPromptsIfNeeded()
                }
            }
            
            // If editing an existing entry, load its content
            if let entry = entry {
                content = entry.content ?? ""
                
                // If the entry has a prompt, select it and show the prompt text
                if let prompt = entry.prompt {
                    selectedPrompt = prompt
                    title = prompt.text ?? "" // Always show the prompt text, not the saved title
                    print("🔧 EDITOR DEBUG: Editing entry with prompt: '\(prompt.text ?? "nil")'")
                } else {
                    // For free-writing entries, show a generic title
                    title = "What's on your mind today?"
                    selectedPrompt = nil
                    print("🔧 EDITOR DEBUG: Editing free-writing entry")
                }
            } else {
                // Otherwise set initial prompt for new entry
                selectInitialPrompt()
                // Load answered prompts from Firestore
                Task {
                    await loadAnsweredPromptsFromFirestore()
                }
            }
        }
    }
    
    // Sync prompts from Firestore when needed
    private func syncPromptsIfNeeded() async {
        // Check if we need fresh prompts (simple check: if less than 5 prompts, refresh)
        if allPrompts.count < 5 {
            print("📝 Syncing journal prompts from Firestore...")
            do {
                try await firestoreService.syncJournalPromptsToLocal(context: viewContext)
                print("✅ Journal prompts synced successfully")
            } catch {
                print("❌ Error syncing journal prompts: \(error)")
            }
        }
    }
    
    private func formattedDate() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEEE, MMM d"
        return formatter.string(from: Date())
    }
    
    private func selectInitialPrompt() {
        if !availablePrompts.isEmpty {
            // Choose a random prompt initially
            currentPromptIndex = Int.random(in: 0..<availablePrompts.count)
            selectedPrompt = availablePrompts[currentPromptIndex]
            title = selectedPrompt?.text ?? "What's on your mind today?"
        } else {
            // Show encouraging message if all prompts have been answered
            if allPrompts.isEmpty {
                title = "What's on your mind today?"
            } else {
                title = "You've answered all available prompts! What else would you like to reflect on?"
            }
            selectedPrompt = nil
        }
    }
    
    private func cycleToNextPrompt() {
        if !availablePrompts.isEmpty {
            // Move to next prompt, wrap around if needed
            currentPromptIndex = (currentPromptIndex + 1) % availablePrompts.count
            selectedPrompt = availablePrompts[currentPromptIndex]
            title = selectedPrompt?.text ?? "What's on your mind today?"
        }
    }
    
    private func loadAnsweredPromptsFromFirestore() async {
        guard let userId = firebaseAuth.currentUserUID else { return }
        
        do {
            // Fetch both the prompts and the user's journal entries from Firestore
            async let promptsTask = firestoreService.fetchJournalPrompts()
            async let entriesTask = firestoreService.fetchJournalEntries(for: userId)
            
            let (prompts, entries) = try await (promptsTask, entriesTask)
            
            // Extract prompt IDs and texts that have been answered
            let answeredIds = Set(entries.compactMap { $0.promptId }.filter { !$0.isEmpty })
            let answeredTexts = Set(entries.compactMap { $0.promptText }.filter { !$0.isEmpty })
            
            await MainActor.run {
                self.firestorePrompts = prompts
                self.answeredPromptIds = answeredIds
                self.answeredPromptTexts = answeredTexts
                self.isLoadingAnsweredPrompts = false
                print("DEBUG: Loaded \(prompts.count) Firestore prompts")
                print("DEBUG: Found \(answeredIds.count) answered prompt IDs: \(answeredIds)")
                print("DEBUG: Found \(answeredTexts.count) answered prompt texts: \(answeredTexts)")
                
                // SPECIFIC DEBUG: Check for the problematic prompt
                let gratefulPromptText = "What's something you're grateful for today?"
                let hasGratefulInTexts = answeredTexts.contains(gratefulPromptText)
                let gratefulPromptInFirestore = prompts.first { $0.text == gratefulPromptText }
                
                print("🔍 GRATEFUL PROMPT DEBUG:")
                print("  Text in answered texts: \(hasGratefulInTexts)")
                print("  Found in Firestore prompts: \(gratefulPromptInFirestore != nil)")
                if let prompt = gratefulPromptInFirestore {
                    let hasGratefulById = answeredIds.contains(prompt.id)
                    print("  Firestore prompt ID: \(prompt.id)")
                    print("  ID in answered IDs: \(hasGratefulById)")
                }
                
                // Check all answered texts for debugging
                print("  All answered texts: \(Array(answeredTexts))")
                
                // Refresh available prompts after loading data
                selectInitialPrompt()
            }
        } catch {
            print("Error loading answered prompts: \(error)")
            await MainActor.run {
                self.isLoadingAnsweredPrompts = false
            }
        }
    }
}

// Reusable loading view with animated logo
struct LoadingView: View {
    let message: String?
    let size: CGFloat
    
    // Allows for optional message and customizable size
    init(message: String? = nil, size: CGFloat = 60) {
        self.message = message
        self.size = size
    }
    
    var body: some View {
        VStack(spacing: 16) {
            // Animated logo
            AnimatedGIFView(gifName: "animated_logo")
                .frame(width: size, height: size)
            
            // Optional message
            if let message = message {
                Text(message)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
            }
        }
        .padding()
    }
}

// Extension to add loading overlay to any view
extension View {
    func loadingOverlay(isLoading: Bool, message: String? = nil) -> some View {
        ZStack {
            self
                .disabled(isLoading)
                .blur(radius: isLoading ? 2 : 0)
            
            if isLoading {
                Color.black.opacity(0.1)
                    .ignoresSafeArea()
                
                LoadingView(message: message)
                    .background(
                        RoundedRectangle(cornerRadius: 16)
                            .fill(Color(red: 0.98, green: 0.97, blue: 0.96))
                            .shadow(color: Color.black.opacity(0.1), radius: 10)
                    )
                    .transition(.opacity)
                    .zIndex(100)
            }
        }
        .animation(.easeInOut, value: isLoading)
    }
}

#Preview {
    // Preview the authentication view
    VStack {
        AuthenticationView(isAuthenticated: .constant(false), firebaseAuth: FirebaseAuthService())
    }
}

// View for adding a new connection/permission using Contacts
struct AddConnectionView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.managedObjectContext) private var viewContext
    
    // Add FirestoreService for syncing permissions
    @StateObject private var firestoreService = FirestoreService()
    
    // Fetch current user
    @FetchRequest(
        sortDescriptors: [NSSortDescriptor(keyPath: \User.createdAt, ascending: true)],
        animation: .default)
    private var users: FetchedResults<User>
    
    // Fetch all existing users (except current user)
    @FetchRequest(
        sortDescriptors: [NSSortDescriptor(keyPath: \User.name, ascending: true)],
        animation: .default)
    private var allUsers: FetchedResults<User>
    
    // State for contacts
    @State private var contacts: [CNContact] = []
    @State private var searchText: String = ""
    @State private var isLoading: Bool = false
    @State private var errorMessage: String? = nil
    @State private var showingSuccess: Bool = false
    @State private var selectedContactName: String = ""
    @State private var isContactsAccessDenied: Bool = false
    
    // Lists for different user categories - now cached
    @State private var activeUsers: [User] = []
    @State private var invitedUsers: [User] = []
    
    // Cached filtered results to avoid recomputation
    @State private var cachedFilteredActiveUsers: [User] = []
    @State private var cachedFilteredInvitedUsers: [User] = []
    @State private var cachedFilteredNonUserContacts: [CNContact] = []
    
    // Debounced search text for performance
    @State private var debouncedSearchText: String = ""
    @State private var searchWorkItem: DispatchWorkItem?
    
    // Cache for existing user names to speed up filtering
    @State private var existingUserNamesCache: Set<String> = []
    
    // App styling constants
    private let backgroundColor = Color(red: 0.98, green: 0.97, blue: 0.96)
    private let buttonCornerRadius: CGFloat = 14
    
    var body: some View {
        NavigationView {
            ZStack {
                // Apply consistent background color
                backgroundColor.edgesIgnoringSafeArea(.all)
                
                Group {
                    if isContactsAccessDenied {
                        // Show settings redirect if contacts access is denied
                        VStack(spacing: 24) {
                            Image(systemName: "person.crop.circle.badge.exclamationmark")
                                .font(.system(size: 64))
                                .foregroundColor(.orange)
                                .padding(.bottom, 8)
                            
                            Text("Contacts Access Required")
                                .font(.title3)
                                .fontWeight(.semibold)
                            
                            Text("Please enable contacts access in Settings to share your Tangle with friends.")
                                .font(.body)
                                .foregroundColor(.secondary)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal)
                                .padding(.bottom, 8)
                            
                            Button("Open Settings") {
                                if let url = URL(string: UIApplication.openSettingsURLString) {
                                    UIApplication.shared.open(url)
                                }
                            }
                            .font(.headline)
                            .foregroundColor(.white)
                            .padding(.horizontal, 24)
                            .padding(.vertical, 12)
                            .background(Color.blue)
                            .cornerRadius(buttonCornerRadius)
                        }
                        .padding(32)
                        .background(
                            RoundedRectangle(cornerRadius: 20)
                                .fill(Color.white)
                                .shadow(color: Color.black.opacity(0.1), radius: 10)
                        )
                        .padding(.horizontal, 24)
                    } else {
                        // Main contacts list view
                        VStack(spacing: 0) {
                            // Search bar - styled consistently with the app
                            HStack {
                                Image(systemName: "magnifyingglass")
                                    .foregroundColor(.gray)
                                
                                TextField("Search Contacts", text: $searchText)
                                    .font(.system(size: 17))
                                                                    .onChange(of: searchText) { _, newValue in
                                    // Debounce search to improve performance
                                    searchWorkItem?.cancel()
                                    let workItem = DispatchWorkItem {
                                        debouncedSearchText = newValue
                                        performFilteringInBackground()
                                    }
                                    searchWorkItem = workItem
                                    // Delay search by 0.3 seconds
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: workItem)
                                }
                                
                                if !searchText.isEmpty {
                                    Button(action: { 
                                        searchText = ""
                                        debouncedSearchText = ""
                                        performFilteringInBackground()
                                    }) {
                                        Image(systemName: "xmark.circle.fill")
                                            .foregroundColor(.gray)
                                    }
                                }
                            }
                            .padding(12)
                            .background(Color.gray.opacity(0.1))
                            .cornerRadius(10)
                            .padding(.horizontal)
                            .padding(.top, 12)
                            .padding(.bottom, 8)
                            
                            if contacts.isEmpty && !isLoading && activeUsers.isEmpty && invitedUsers.isEmpty {
                                // Empty state - styled to match other empty states in the app
                                VStack(spacing: 16) {
                                    Image(systemName: "person.3")
                                        .font(.system(size: 48))
                                        .foregroundColor(.gray)
                                        .padding(.top, 50)
                                    
                                    Text("No Contacts Found")
                                        .font(.headline)
                                        .foregroundColor(.gray)
                                    
                                    Text("Add contacts to your address book to share your Tangle with them.")
                                        .font(.subheadline)
                                        .foregroundColor(.gray)
                                        .multilineTextAlignment(.center)
                                        .frame(maxWidth: 280)
                                }
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                            } else if isLoading {
                                // Loading state with animated logo for consistency
                                LoadingView(message: "Loading Contacts...")
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                            } else {
                                // Contacts list with sections - Clubhouse style
                                ScrollView {
                                    // Use LazyVStack for better performance with large lists
                                    LazyVStack(spacing: 0) {
                                        // Active users not yet connected section
                                        if !cachedFilteredActiveUsers.isEmpty {
                                            Section {
                                                ForEach(cachedFilteredActiveUsers, id: \.id) { user in
                                                    activeUserRow(user: user)
                                                }
                                            } header: {
                                                sectionHeader(title: "Already Using Tangle")
                                            }
                                        }
                                        
                                        // Invited users section
                                        if !cachedFilteredInvitedUsers.isEmpty {
                                            Section {
                                                ForEach(cachedFilteredInvitedUsers, id: \.id) { user in
                                                    invitedUserRow(user: user)
                                                }
                                            } header: {
                                                sectionHeader(title: "Invited")
                                            }
                                        }
                                        
                                        // New users section
                                        if !cachedFilteredNonUserContacts.isEmpty {
                                            Section {
                                                ForEach(Array(cachedFilteredNonUserContacts.enumerated()), id: \.offset) { index, contact in
                                                    contactRow(contact: contact, isLast: index == cachedFilteredNonUserContacts.count - 1)
                                                }
                                            } header: {
                                                sectionHeader(title: "Invite to Tangle")
                                            }
                                        }
                                        
                                        Spacer(minLength: 40) // Add some bottom padding
                                    }
                                }
                            }
                        }
                        .background(backgroundColor)
                    }
                }
            }
            .navigationTitle("Share Your Tangle")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Cancel") {
                        dismiss()
                    }
                    .fontWeight(.medium)
                    .foregroundColor(.blue)
                }
            }
            .alert("Tangle Shared!", isPresented: $showingSuccess) {
                Button("OK") {
                    dismiss()
                }
            } message: {
                Text("Your Tangle has been shared with \(selectedContactName).")
            }
            .onAppear {
                loadContacts()
                categorizeUsers()
            }
        }
        .colorScheme(.light) // Force light mode for consistent appearance
    }
    
    // MARK: - Row Views (extracted for performance)
    
    private func sectionHeader(title: String) -> some View {
        HStack {
            Text(title)
                                            .font(.headline)
                                            .foregroundColor(.black)
            Spacer()
        }
        .padding(.horizontal)
        .padding(.top, 20)
        .padding(.bottom, 12)
    }
    
    private func activeUserRow(user: User) -> some View {
        VStack(spacing: 0) {
                                                Button(action: {
                                                    shareWithExistingUser(user)
                                                }) {
                                                    HStack {
                    userAvatar(name: user.name, color: .blue)
                                                        
                                                        Text(user.name ?? "Unknown")
                                                            .font(.system(size: 17, weight: .medium))
                                                            .padding(.leading, 10)
                                                        
                                                        Spacer()
                                                        
                                                        Button(action: {
                                                            shareWithExistingUser(user)
                                                        }) {
                                                            Text("Connect")
                                                                .font(.subheadline.weight(.medium))
                                                                .padding(.horizontal, 14)
                                                                .padding(.vertical, 7)
                                                                .background(Color.blue)
                                                                .foregroundColor(.white)
                                                                .cornerRadius(buttonCornerRadius)
                                                        }
                                                    }
                                                }
                                                .buttonStyle(PlainButtonStyle())
            .padding(.horizontal)
            .padding(.vertical, 12)
            .background(Color.white)
            
            Divider()
                .padding(.leading, 74) // Align with text start
        }
    }
    
    private func invitedUserRow(user: User) -> some View {
        VStack(spacing: 0) {
            HStack {
                userAvatar(name: user.name, color: .orange)
                
                Text(user.name ?? "Unknown")
                    .font(.system(size: 17, weight: .medium))
                    .padding(.leading, 10)
                
                Spacer()
                
                Text("Pending")
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Color.orange.opacity(0.2))
                    .foregroundColor(Color.orange)
                    .cornerRadius(buttonCornerRadius)
            }
            .padding(.horizontal)
            .padding(.vertical, 12)
            .background(Color.white)
            
            Divider()
                .padding(.leading, 74) // Align with text start
        }
    }
    
    private func contactRow(contact: CNContact, isLast: Bool = false) -> some View {
        VStack(spacing: 0) {
                                            Button(action: {
                                                sendInviteToContact(contact)
                                            }) {
                                                HStack {
                                                        let name = CNContactFormatter.string(from: contact, style: .fullName) ?? "?"
                    userAvatar(name: name, color: .gray)
                                                    
                    Text(name)
                                                        .font(.system(size: 17, weight: .medium))
                                                        .padding(.leading, 10)
                                                    
                                                    Spacer()
                                                    
                                                    Button(action: {
                                                        sendInviteToContact(contact)
                                                    }) {
                                                        Text("Invite")
                                                            .font(.subheadline.weight(.medium))
                                                            .padding(.horizontal, 14)
                                                            .padding(.vertical, 7)
                                                            .background(Color.green)
                                                            .foregroundColor(.white)
                                                            .cornerRadius(buttonCornerRadius)
                                                    }
                                                }
                                            }
                                            .buttonStyle(PlainButtonStyle())
            .padding(.horizontal)
            .padding(.vertical, 12)
            .background(Color.white)
            
            if !isLast {
                Divider()
                    .padding(.leading, 74) // Align with text start
                            }
                        }
                    }
    
    private func userAvatar(name: String?, color: Color) -> some View {
        ZStack {
            Circle()
                .fill(color.opacity(0.2))
                .frame(width: 44, height: 44)
            
            Text(name?.prefix(1).uppercased() ?? "?")
                .font(.headline)
                .foregroundColor(color)
                }
            }
    
    // MARK: - Optimized filtering methods
    
    private func performFilteringInBackground() {
        // Perform filtering on background queue to avoid blocking UI
        Task {
            let searchTerm = debouncedSearchText.lowercased()
            
            // Filter users on background thread
            let filteredActive = await filterUsers(activeUsers, searchTerm: searchTerm)
            let filteredInvited = await filterUsers(invitedUsers, searchTerm: searchTerm)
            
            // Filter contacts on background thread
            let filteredContacts = await filterContacts(contacts, searchTerm: searchTerm)
            
            // Update UI on main thread
            await MainActor.run {
                self.cachedFilteredActiveUsers = filteredActive
                self.cachedFilteredInvitedUsers = filteredInvited
                self.cachedFilteredNonUserContacts = filteredContacts
            }
        }
    }
    
    private func filterUsers(_ users: [User], searchTerm: String) async -> [User] {
        if searchTerm.isEmpty {
            return users
        }
        
        return users.filter { user in
            user.name?.lowercased().contains(searchTerm) ?? false
        }
    }
    
    private func filterContacts(_ contacts: [CNContact], searchTerm: String) async -> [CNContact] {
        // Filter out contacts that match existing users
        let nonUserContacts = contacts.filter { contact in
            let fullName = CNContactFormatter.string(from: contact, style: .fullName)?.lowercased() ?? ""
            return !existingUserNamesCache.contains(fullName)
        }
        
        if searchTerm.isEmpty {
            return nonUserContacts
        } else {
            return nonUserContacts.filter { contact in
                let fullName = CNContactFormatter.string(from: contact, style: .fullName) ?? ""
                return fullName.lowercased().contains(searchTerm)
            }
        }
    }
    
    // Categorize users into active and invited
    private func categorizeUsers() {
        guard let currentUser = users.first else { return }
        
        // Reset categories
        activeUsers = []
        invitedUsers = []
        
        // Build cache of existing user names for faster filtering
        existingUserNamesCache = Set(allUsers.compactMap { $0.name?.lowercased() })
        
        // Skip current user
        let otherUsers = allUsers.filter { $0.id != currentUser.id }
        
        for user in otherUsers {
            // Check user status
            if user.status == "invited" {
                // User is invited but hasn't signed up yet
                invitedUsers.append(user)
        } else {
                // User is active
                let hasPermission = hasConnectionWithUser(user, currentUser: currentUser)
                
                if !hasPermission {
                    // User is active but not connected - show them in the list
                    activeUsers.append(user)
                }
                // Skip users we're already connected with
            }
        }
        
        // Initial filtering with empty search
        performFilteringInBackground()
    }
    
    // Check if there's a connection/permission between two users
    private func hasConnectionWithUser(_ user: User, currentUser: User) -> Bool {
        let fetchRequest: NSFetchRequest<TanglePermission> = TanglePermission.fetchRequest()
        fetchRequest.predicate = NSPredicate(format: "(grantedBy == %@ AND grantedTo == %@) OR (grantedBy == %@ AND grantedTo == %@)", 
                                           currentUser, user, user, currentUser)
        
        do {
            let count = try viewContext.count(for: fetchRequest)
            return count > 0
        } catch {
            print("Error checking connection: \(error)")
            return false
        }
    }
    
    // Load contacts from address book
    private func loadContacts() {
        isLoading = true
        
        let store = CNContactStore()
        store.requestAccess(for: .contacts) { granted, error in
                if granted {
                // Fetch contacts on background queue
                DispatchQueue.global(qos: .userInitiated).async {
                    self.fetchContacts()
                }
                } else {
                    // Access denied
                DispatchQueue.main.async {
                    self.isContactsAccessDenied = true
                    self.isLoading = false
                    if let error = error {
                        print("Error requesting contacts access: \(error)")
                    }
                }
            }
        }
    }
    
    // Fetch contacts from the address book
    private func fetchContacts() {
        let store = CNContactStore()
        // Create proper key descriptors
        let keysToFetch: [CNKeyDescriptor] = [
            CNContactGivenNameKey as CNKeyDescriptor,
            CNContactFamilyNameKey as CNKeyDescriptor,
            CNContactEmailAddressesKey as CNKeyDescriptor,
            CNContactPhoneNumbersKey as CNKeyDescriptor,
            CNContactIdentifierKey as CNKeyDescriptor,
            CNContactFormatter.descriptorForRequiredKeys(for: .fullName)
        ]
        
        do {
            // Get all containers (sources of contacts)
            let containers = try store.containers(matching: nil)
            
            var allContacts: [CNContact] = []
            
            // Fetch contacts from each container
            for container in containers {
                let predicate = CNContact.predicateForContactsInContainer(withIdentifier: container.identifier)
                let containerContacts = try store.unifiedContacts(matching: predicate, keysToFetch: keysToFetch)
                allContacts.append(contentsOf: containerContacts)
            }
            
            // Filter out contacts with no displayable name
            allContacts = allContacts.filter { contact in
                let name = CNContactFormatter.string(from: contact, style: .fullName)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return !name.isEmpty
            }
            
            // Sort contacts by name
            allContacts.sort { (contact1, contact2) -> Bool in
                let name1 = CNContactFormatter.string(from: contact1, style: .fullName) ?? ""
                let name2 = CNContactFormatter.string(from: contact2, style: .fullName) ?? ""
                return name1 < name2
            }
            
            DispatchQueue.main.async {
                self.contacts = allContacts
                self.isLoading = false
                // Perform initial filtering
                self.performFilteringInBackground()
            }
        } catch {
            DispatchQueue.main.async {
                self.errorMessage = "Error loading contacts: \(error.localizedDescription)"
                self.isLoading = false
            }
        }
    }
    
    // Share with an existing user
    private func shareWithExistingUser(_ user: User) {
        // Start loading
        isLoading = true
        errorMessage = nil
        
        selectedContactName = user.name ?? "Unknown"
        
        // Get the current user and their tangle
        guard let currentUser = users.first, let tangle = currentUser.tangle else {
            errorMessage = "Unable to access your Tangle"
            isLoading = false
            return
        }
        
        // Check if permission already exists
        let fetchRequest: NSFetchRequest<TanglePermission> = TanglePermission.fetchRequest()
        fetchRequest.predicate = NSPredicate(format: "grantedBy == %@ AND grantedTo == %@", currentUser, user)
        
        do {
            let existingPermissions = try viewContext.fetch(fetchRequest)
            
            if !existingPermissions.isEmpty {
                errorMessage = "Permission already exists"
                isLoading = false
                showingSuccess = true
            } else {
                // Create the permission
                let permission = TanglePermission(context: viewContext)
                permission.id = UUID()
                permission.createdAt = Date()
                permission.grantedBy = currentUser
                permission.grantedTo = user
                permission.tangle = tangle
                
                // Save to CoreData
                try viewContext.save()
                
                // Sync to Firestore
                Task {
                    do {
                        try await firestoreService.saveTanglePermission(permission)
                        print("Successfully synced permission to Firestore")
                    } catch {
                        print("Error syncing permission to Firestore: \(error)")
                    }
                }
                
                // Post notification to refresh connections lists
                NotificationCenter.default.post(
                    name: NSNotification.Name("TangleSharingCompleted"),
                    object: nil
                )
                
                // Show success and dismiss
                isLoading = false
                showingSuccess = true
            }
        } catch {
            errorMessage = "Error creating permission: \(error.localizedDescription)"
            isLoading = false
        }
    }
    
    // Send an invite to a contact who doesn't have the app yet
    private func sendInviteToContact(_ contact: CNContact) {
        // Get contact's name
        let contactName = CNContactFormatter.string(from: contact, style: .fullName) ?? "Unknown"
        selectedContactName = contactName
        
        // Create a user for the contact with "invited" status
        let contactUser = User(context: viewContext)
        contactUser.id = UUID()
        contactUser.name = contactName
        contactUser.createdAt = Date()
        contactUser.status = "invited" // Mark as invited, not active
        
        // Store contact info for future reference
        if let email = contact.emailAddresses.first?.value as String? {
            UserDefaults.standard.set(email, forKey: "email_\(contactUser.id?.uuidString ?? "")")
        }
        
        // Store phone number if available
        if let phone = contact.phoneNumbers.first?.value.stringValue {
            UserDefaults.standard.set(phone, forKey: "phone_\(contactUser.id?.uuidString ?? "")")
        }
        
        // Don't create a Tangle for invited users - they'll get one when they sign up
        
        // Get the current user and their tangle
        guard let currentUser = users.first, let tangle = currentUser.tangle else {
            errorMessage = "Unable to access your Tangle"
            return
        }
        
        // Create the permission (pre-authorized for when they sign up)
        let permission = TanglePermission(context: viewContext)
        permission.id = UUID()
        permission.createdAt = Date()
        permission.grantedBy = currentUser
        permission.grantedTo = contactUser
        permission.tangle = tangle
        
        // Save to CoreData
        do {
            try viewContext.save()
            
            // Sync to Firestore
            Task {
                do {
                    try await firestoreService.saveTanglePermission(permission)
                    print("Successfully synced invited user permission to Firestore")
                } catch {
                    print("Error syncing invited user permission to Firestore: \(error)")
                }
            }
            
            // Reload the categories to show the invited user immediately
            categorizeUsers()
            
            // Post notification to refresh connections lists
            NotificationCenter.default.post(
                name: NSNotification.Name("TangleSharingCompleted"),
                object: nil
            )
            
            // On iOS we can send SMS invites directly
            let phone = contact.phoneNumbers.first?.value.stringValue
            if let phoneNumber = phone, let url = URL(string: "sms:\(phoneNumber)&body=I'm using Tangle to reflect on my thoughts and I'd like to share my insights with you. Download the app to connect: https://example.com/tangle") {
                UIApplication.shared.open(url)
            }
            
            // Show success in either case
            showingSuccess = true
            
        } catch {
            errorMessage = "Error creating permission: \(error.localizedDescription)"
        }
    }
}

// Invite Sheet View for sharing Tangle links
struct InviteSheetView: View {
    @Binding var isPresented: Bool
    @Binding var inviteCode: String
    @Binding var showingInviteSuccess: Bool
    
    var body: some View {
        NavigationView {
            VStack(spacing: 24) {
                // Header
                VStack(spacing: 8) {
                    Image(systemName: "link.circle.fill")
                        .font(.system(size: 60))
                        .foregroundColor(.blue)
                    
                    Text("Share Your Tangle")
                        .font(.title2)
                        .fontWeight(.bold)
                    
                    Text("Send this secure, one-time link to friends so they can connect with your Tangle")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                }
                .padding(.top, 20)
                
                // Invite Link Display
                VStack(spacing: 16) {
                    Text("Your Invite Link")
                        .font(.headline)
                        .foregroundColor(.primary)
                    
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("tangle://join/\(inviteCode)")
                                .font(.system(.body, design: .monospaced))
                                .foregroundColor(.blue)
                                .padding()
                                .background(Color.blue.opacity(0.1))
                                .cornerRadius(8)
                            
                            Text("Expires in 24 hours • One-time use")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        
                        Button(action: {
                            copyToClipboard("tangle://join/\(inviteCode)")
                        }) {
                            Image(systemName: "doc.on.doc")
                                .font(.title3)
                                .foregroundColor(.blue)
                        }
                    }
                }
                .padding()
                .background(Color.white)
                .cornerRadius(12)
                .shadow(color: Color.black.opacity(0.1), radius: 4, x: 0, y: 2)
                
                // Share Button
                Button(action: {
                    shareInviteLink()
                }) {
                    HStack {
                        Image(systemName: "square.and.arrow.up")
                            .font(.headline)
                        
                        Text("Share Link")
                            .font(.headline)
                            .fontWeight(.semibold)
                    }
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding()
                    .background(Color.blue)
                    .cornerRadius(12)
                }
                .padding(.horizontal)
                
                // Instructions
                VStack(alignment: .leading, spacing: 8) {
                    Text("How it works:")
                        .font(.headline)
                        .fontWeight(.semibold)
                    
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .top) {
                            Text("1.")
                                .fontWeight(.semibold)
                            Text("Share the secure link with friends via text, email, or social media")
                        }
                        
                        HStack(alignment: .top) {
                            Text("2.")
                                .fontWeight(.semibold)
                            Text("The link expires in 24 hours and can only be used once")
                        }
                        
                        HStack(alignment: .top) {
                            Text("3.")
                                .fontWeight(.semibold)
                            Text("When they tap it, they'll automatically connect to your Tangle")
                        }
                    }
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                }
                .padding()
                .background(Color.gray.opacity(0.1))
                .cornerRadius(12)
                .padding(.horizontal)
                
                Spacer()
            }
            .background(Color(red: 0.98, green: 0.97, blue: 0.96))
            .navigationTitle("Invite Friends")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") {
                        isPresented = false
                    }
                    .fontWeight(.medium)
                    .foregroundColor(.blue)
                }
            }
        }
        .colorScheme(.light)
    }
    
    private func copyToClipboard(_ text: String) {
        UIPasteboard.general.string = text
        // Show brief success feedback
        showingInviteSuccess = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            showingInviteSuccess = false
        }
    }
    
    private func shareInviteLink() {
        let inviteText = """
        Join me on Tangle! 
        
        Tap this secure link to connect (expires in 24 hours):
        tangle://join/\(inviteCode)
        
        If you don't have Tangle yet, let me know and I'll send you the TestFlight invite!
        """
        
        let activityVC = UIActivityViewController(
            activityItems: [inviteText],
            applicationActivities: nil
        )
        
        // Find the topmost view controller to avoid modal presentation conflicts
        if let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
           let window = windowScene.windows.first {
            
            var topController = window.rootViewController
            while let presentedViewController = topController?.presentedViewController {
                topController = presentedViewController
            }
            
            // Present from the topmost controller
            topController?.present(activityVC, animated: true)
        }
    }
    }
    
// Section header component for the profile view


    