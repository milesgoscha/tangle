//
//  Persistence.swift
//  tangle
//
//  Created by Miles Goscha on 5/15/25.
//

import CoreData
import Foundation

struct PersistenceController {
    static let shared = PersistenceController()

    @MainActor
    static let preview: PersistenceController = {
        let result = PersistenceController(inMemory: true)
        let viewContext = result.container.viewContext
        
        // Create sample data for preview
        createSampleData(in: viewContext)
        
        return result
    }()
    
    @MainActor
    private static func createSampleData(in context: NSManagedObjectContext) {
        // Create sample user
        let user = NSEntityDescription.insertNewObject(forEntityName: "User", into: context)
        user.setValue(UUID(), forKey: "id")
        user.setValue("Sample User", forKey: "name")
        user.setValue("user@example.com", forKey: "email")
        user.setValue(Date(), forKey: "createdAt")
        user.setValue("active", forKey: "status")
        
        // Create user's tangle
        let tangle = NSEntityDescription.insertNewObject(forEntityName: "Tangle", into: context)
        tangle.setValue(UUID(), forKey: "id")
        tangle.setValue(Date(), forKey: "lastUpdated")
        tangle.setValue(user, forKey: "user")
        user.setValue(tangle, forKey: "tangle")
        
        // Create sample journal prompts
        let prompts = [
            "Has a stranger ever changed your life?",
            "What is a dream you've let go of?",
            "Is there a feeling you miss?",
            "What do your shoes tell others about you?",
            "What reality show are you most likely to binge watch?"
        ]
        
        var journalPrompts: [NSManagedObject] = []
        
        for (index, promptText) in prompts.enumerated() {
            let prompt = NSEntityDescription.insertNewObject(forEntityName: "JournalPrompt", into: context)
            prompt.setValue(UUID(), forKey: "id")
            prompt.setValue(promptText, forKey: "text")
            prompt.setValue(Date(), forKey: "createdAt")
            prompt.setValue(true, forKey: "isActive")
            prompt.setValue(Int16(index), forKey: "sortOrder")
            journalPrompts.append(prompt)
        }
        
        // Create sample journal entries
        for i in 0..<3 {
            let entry = NSEntityDescription.insertNewObject(forEntityName: "JournalEntry", into: context)
            entry.setValue(UUID(), forKey: "id")
            entry.setValue(journalPrompts[i].value(forKey: "text"), forKey: "title")
            entry.setValue("Sample journal entry \(i+1). This is what the user wrote in response to the prompt.", forKey: "content")
            let entryDate = Date().addingTimeInterval(Double(-i) * 86400) // Each a day apart
            entry.setValue(entryDate, forKey: "createdAt")
            entry.setValue(entryDate, forKey: "updatedAt")
            entry.setValue(user, forKey: "user")
            entry.setValue(journalPrompts[i], forKey: "prompt")
        }
        
        // Create a sample connection with another user
        let otherUser = NSEntityDescription.insertNewObject(forEntityName: "User", into: context)
        otherUser.setValue(UUID(), forKey: "id")
        otherUser.setValue("Friend User", forKey: "name")
        otherUser.setValue("friend@example.com", forKey: "email")
        otherUser.setValue(Date(), forKey: "createdAt")
        
        let otherTangle = NSEntityDescription.insertNewObject(forEntityName: "Tangle", into: context)
        otherTangle.setValue(UUID(), forKey: "id")
        otherTangle.setValue(Date(), forKey: "lastUpdated")
        otherTangle.setValue(otherUser, forKey: "user")
        otherUser.setValue(otherTangle, forKey: "tangle")
        
        // Create permission (user has access to friend's tangle)
        let permission = NSEntityDescription.insertNewObject(forEntityName: "TanglePermission", into: context)
        permission.setValue(UUID(), forKey: "id")
        permission.setValue(Date(), forKey: "createdAt")
        permission.setValue(otherTangle, forKey: "tangle")
        permission.setValue(otherUser, forKey: "grantedBy")
        permission.setValue(user, forKey: "grantedTo")
        
        // Create a sample conversation
        let conversation = NSEntityDescription.insertNewObject(forEntityName: "TangleConversation", into: context)
        conversation.setValue(UUID(), forKey: "id")
        conversation.setValue(Date(), forKey: "lastUpdated")
        conversation.setValue(false, forKey: "isWithOwnTangle")
        conversation.setValue(user, forKey: "user")
        conversation.setValue(otherTangle, forKey: "tangle")
        
        // Add some messages to the conversation
        let message1 = NSEntityDescription.insertNewObject(forEntityName: "Message", into: context)
        message1.setValue(UUID(), forKey: "id")
        message1.setValue("How do you handle stress?", forKey: "content")
        message1.setValue(Date().addingTimeInterval(-3600), forKey: "timestamp")
        message1.setValue(true, forKey: "isFromUser")
        message1.setValue(conversation, forKey: "conversation")
        
        let message2 = NSEntityDescription.insertNewObject(forEntityName: "Message", into: context)
        message2.setValue(UUID(), forKey: "id")
        message2.setValue("I find that taking deep breaths and focusing on what I can control helps me manage stress effectively.", forKey: "content")
        message2.setValue(Date().addingTimeInterval(-3500), forKey: "timestamp")
        message2.setValue(false, forKey: "isFromUser")
        message2.setValue(conversation, forKey: "conversation")
        
        do {
            try context.save()
        } catch {
            let nsError = error as NSError
            fatalError("Unresolved error \(nsError), \(nsError.userInfo)")
        }
    }

    let container: NSPersistentContainer

    init(inMemory: Bool = false) {
        container = NSPersistentContainer(name: "tangle")
        if inMemory {
            container.persistentStoreDescriptions.first!.url = URL(fileURLWithPath: "/dev/null")
        }
        container.loadPersistentStores(completionHandler: { (storeDescription, error) in
            if let error = error as NSError? {
                /*
                 Typical reasons for an error here include:
                 * The parent directory does not exist, cannot be created, or disallows writing.
                 * The persistent store is not accessible, due to permissions or data protection when the device is locked.
                 * The device is out of space.
                 * The store could not be migrated to the current model version.
                 Check the error message to determine what the actual problem was.
                 */
                fatalError("Unresolved error \(error), \(error.userInfo)")
            }
        })
        container.viewContext.automaticallyMergesChangesFromParent = true
    }
}
