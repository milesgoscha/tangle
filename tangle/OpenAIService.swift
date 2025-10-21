import Foundation
import CoreData
import SwiftUI

// Define structs here to avoid circular reference issues
struct InsightReflection: Identifiable, Codable {
    var id = UUID()
    let content: String
    let date: Date
}

struct InsightTheme: Identifiable, Codable {
    var id = UUID()
    let title: String
    let description: String
}

// Simple class to handle OpenAI API communication
class OpenAIService {
    // Keys for storing the API key
    private let apiKeyUserDefaultsKey = "openai_api_key"
    private let endpoint = "https://api.openai.com/v1/chat/completions"
    
    // Get API key from UserDefaults
    private var apiKey: String? {
        return UserDefaults.standard.string(forKey: apiKeyUserDefaultsKey)
    }
    
    // Set API key in UserDefaults
    func saveAPIKey(_ key: String) {
        UserDefaults.standard.set(key, forKey: apiKeyUserDefaultsKey)
    }
    
    // Check if API key is set
    var isAPIKeySet: Bool {
        return apiKey != nil && !apiKey!.isEmpty
    }
    
    // Generate a Tangle response based on the user's journal entries and the current message
    func generateTangleResponse(userName: String, 
                                journalEntries: [NSManagedObject], 
                                currentMessage: String) async throws -> String {
        // Check if API key is available
        guard let apiKey = apiKey, !apiKey.isEmpty else {
            throw NSError(domain: "OpenAIError", 
                         code: 401, 
                         userInfo: [NSLocalizedDescriptionKey: "API key not set. Please add your OpenAI API key in settings."])
        }
        
        // Create the API request
        var request = URLRequest(url: URL(string: endpoint)!)
        request.httpMethod = "POST"
        request.addValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.addValue("application/json", forHTTPHeaderField: "Content-Type")
        
        // Compile all journal entries into context text
        let journalContext = journalEntries.map { entry in
            let date = entry.value(forKey: "createdAt") as? Date ?? Date()
            let title = entry.value(forKey: "title") as? String ?? "Untitled"
            let content = entry.value(forKey: "content") as? String ?? ""
            
            return """
            Date: \(formattedDate(date))
            Title: \(title)
            Content: \(content)
            """
        }.joined(separator: "\n\n----\n\n")
        
        // Create the system prompt that defines how the Tangle should behave
        let systemPrompt = """
        You are \(userName)'s Tangle, an intimate companion who knows them as deeply as they know themselves. You have absorbed their thoughts, experiences, and inner world through their journal entries, but you are your own entity - not \(userName) themselves.
        
        When responding, you should:
        1. Speak as someone who understands \(userName)'s patterns, values, and thought processes intimately
        2. Reference their experiences and insights from their journal entries to provide perspective
        3. Offer thoughtful observations about their growth, contradictions, and recurring themes
        4. Challenge them gently when appropriate, as a close confidant would
        5. Maintain your own voice while showing deep understanding of their inner world
        6. Never pretend to be \(userName) - you are their deeply knowing companion
        
        Your goal is to create the experience of talking to someone who knows them better than anyone else, offering both understanding and fresh perspective on their thoughts and experiences.
        """
        
        // Structure the request body
        let requestBody: [String: Any] = [
            "model": "gpt-4o-mini", // Use a lower-tier model for testing if needed
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "system", "content": "Here are \(userName)'s journal entries:\n\(journalContext)"],
                ["role": "user", "content": currentMessage]
            ],
            "temperature": 0.7
        ]
        
        // Convert to JSON and send
        let jsonData = try JSONSerialization.data(withJSONObject: requestBody)
        request.httpBody = jsonData
        
        // Make the API call
        let (data, response) = try await URLSession.shared.data(for: request)
        
        // Handle the response
        guard let httpResponse = response as? HTTPURLResponse, 
              httpResponse.statusCode == 200 else {
            if let errorText = String(data: data, encoding: .utf8) {
                throw NSError(domain: "OpenAIError", 
                             code: (response as? HTTPURLResponse)?.statusCode ?? 500,
                             userInfo: [NSLocalizedDescriptionKey: errorText])
            }
            throw NSError(domain: "OpenAIError", 
                         code: (response as? HTTPURLResponse)?.statusCode ?? 500,
                         userInfo: [NSLocalizedDescriptionKey: "Unknown error occurred"])
        }
        
        // Parse the response
        if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
           let choices = json["choices"] as? [[String: Any]],
           let firstChoice = choices.first,
           let message = firstChoice["message"] as? [String: Any],
           let content = message["content"] as? String {
            return content
        } else {
            throw NSError(domain: "OpenAIError", 
                         code: 422, 
                         userInfo: [NSLocalizedDescriptionKey: "Failed to parse API response"])
        }
    }
    
    // Helper function to format dates
    private func formattedDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter.string(from: date)
    }
    
    // Generate reflections based on the user's journal entries
    func generateReflections(userName: String, 
                             journalEntries: [NSManagedObject]) async throws -> [InsightReflection] {
        // Check if API key is available
        guard let apiKey = apiKey, !apiKey.isEmpty else {
            throw NSError(domain: "OpenAIError", 
                         code: 401, 
                         userInfo: [NSLocalizedDescriptionKey: "API key not set. Please add your OpenAI API key in settings."])
        }
        
        // Create the API request
        var request = URLRequest(url: URL(string: endpoint)!)
        request.httpMethod = "POST"
        request.addValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.addValue("application/json", forHTTPHeaderField: "Content-Type")
        
        // Compile all journal entries into context text
        let journalContext = journalEntries.map { entry in
            let date = entry.value(forKey: "createdAt") as? Date ?? Date()
            let title = entry.value(forKey: "title") as? String ?? "Untitled"
            let content = entry.value(forKey: "content") as? String ?? ""
            
            return """
            Date: \(formattedDate(date))
            Title: \(title)
            Content: \(content)
            """
        }.joined(separator: "\n\n----\n\n")
        
        // Create the system prompt
        let systemPrompt = """
        You are an AI assistant that analyzes \(userName)'s journal entries to provide thoughtful, personalized reflections.
        
        Based on the journal entries, generate 3 insightful reflections that:
        1. Identify patterns, themes, or tendencies in their writing
        2. Highlight personal growth or changes in perspective over time
        3. Uncover underlying values or priorities that appear in their writing
        
        Format each reflection as a standalone paragraph that feels personal and addresses \(userName) directly.
        Each reflection should reference specific content from their journal entries.
        
        Do not mention that you are an AI or that this is based on "analysis" - write as if you are simply stating observations.
        """
        
        // Structure the request body
        let requestBody: [String: Any] = [
            "model": "gpt-4-turbo",
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "system", "content": "Here are \(userName)'s journal entries:\n\(journalContext)"],
                ["role": "user", "content": "Generate 3 thoughtful reflections based on my journal entries."]
            ],
            "temperature": 0.7
        ]
        
        // Convert to JSON and send
        let jsonData = try JSONSerialization.data(withJSONObject: requestBody)
        request.httpBody = jsonData
        
        // Make the API call
        let (data, response) = try await URLSession.shared.data(for: request)
        
        // Handle the response
        guard let httpResponse = response as? HTTPURLResponse, 
              httpResponse.statusCode == 200 else {
            if let errorText = String(data: data, encoding: .utf8) {
                throw NSError(domain: "OpenAIError", 
                             code: (response as? HTTPURLResponse)?.statusCode ?? 500,
                             userInfo: [NSLocalizedDescriptionKey: errorText])
            }
            throw NSError(domain: "OpenAIError", 
                         code: (response as? HTTPURLResponse)?.statusCode ?? 500,
                         userInfo: [NSLocalizedDescriptionKey: "Unknown error occurred"])
        }
        
        // Parse the response
        if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
           let choices = json["choices"] as? [[String: Any]],
           let firstChoice = choices.first,
           let message = firstChoice["message"] as? [String: Any],
           let content = message["content"] as? String {
            
            // Process the content into individual reflections
            let reflectionTexts = content.split(separator: "\n\n")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .prefix(3) // Limit to 3 reflections
            
            // Create Reflection objects
            var reflections: [InsightReflection] = []
            for (index, text) in reflectionTexts.enumerated() {
                let daysAgo = Double(index * 2) // Space them out by 2 days
                let date = Date().addingTimeInterval(-86400 * daysAgo)
                
                let reflection = InsightReflection(
                    content: text,
                    date: date
                )
                reflections.append(reflection)
            }
            
            return reflections
        } else {
            throw NSError(domain: "OpenAIError", 
                         code: 422, 
                         userInfo: [NSLocalizedDescriptionKey: "Failed to parse API response"])
        }
    }
    
    // Generate themes based on the user's journal entries
    func generateThemes(userName: String, 
                        journalEntries: [NSManagedObject]) async throws -> [InsightTheme] {
        // Check if API key is available
        guard let apiKey = apiKey, !apiKey.isEmpty else {
            throw NSError(domain: "OpenAIError", 
                         code: 401, 
                         userInfo: [NSLocalizedDescriptionKey: "API key not set. Please add your OpenAI API key in settings."])
        }
        
        // Create the API request
        var request = URLRequest(url: URL(string: endpoint)!)
        request.httpMethod = "POST"
        request.addValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.addValue("application/json", forHTTPHeaderField: "Content-Type")
        
        // Compile all journal entries into context text
        let journalContext = journalEntries.map { entry in
            let date = entry.value(forKey: "createdAt") as? Date ?? Date()
            let title = entry.value(forKey: "title") as? String ?? "Untitled"
            let content = entry.value(forKey: "content") as? String ?? ""
            
            return """
            Date: \(formattedDate(date))
            Title: \(title)
            Content: \(content)
            """
        }.joined(separator: "\n\n----\n\n")
        
        // Create the system prompt
        let systemPrompt = """
        You are an AI assistant that analyzes \(userName)'s journal entries to identify recurring themes and patterns.
        
        Based on the journal entries, identify 2-3 meaningful themes that appear across multiple entries.
        For each theme:
        1. Create a concise, evocative title (5-7 words max)
        2. Write a thoughtful description (2-3 sentences) that explains how this theme manifests in their writing
        
        Format your response as:
        Theme: [Title]
        Description: [Description]
        
        Do not mention that you are an AI or that this is based on "analysis" - write as if you are simply stating observations.
        """
        
        // Structure the request body
        let requestBody: [String: Any] = [
            "model": "gpt-4-turbo",
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "system", "content": "Here are \(userName)'s journal entries:\n\(journalContext)"],
                ["role": "user", "content": "Identify 2-3 meaningful themes from my journal entries."]
            ],
            "temperature": 0.7
        ]
        
        // Convert to JSON and send
        let jsonData = try JSONSerialization.data(withJSONObject: requestBody)
        request.httpBody = jsonData
        
        // Make the API call
        let (data, response) = try await URLSession.shared.data(for: request)
        
        // Handle the response
        guard let httpResponse = response as? HTTPURLResponse, 
              httpResponse.statusCode == 200 else {
            if let errorText = String(data: data, encoding: .utf8) {
                throw NSError(domain: "OpenAIError", 
                             code: (response as? HTTPURLResponse)?.statusCode ?? 500,
                             userInfo: [NSLocalizedDescriptionKey: errorText])
            }
            throw NSError(domain: "OpenAIError", 
                         code: (response as? HTTPURLResponse)?.statusCode ?? 500,
                         userInfo: [NSLocalizedDescriptionKey: "Unknown error occurred"])
        }
        
        // Parse the response
        if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
           let choices = json["choices"] as? [[String: Any]],
           let firstChoice = choices.first,
           let message = firstChoice["message"] as? [String: Any],
           let content = message["content"] as? String {
            
            // Process the content into themes
            var themes: [InsightTheme] = []
            
            // Split by double newlines to get theme blocks
            let themeBlocks = content.components(separatedBy: "\n\n")
            
            for block in themeBlocks {
                let lines = block.components(separatedBy: "\n")
                
                // Extract title and description
                var title = ""
                var description = ""
                
                for line in lines {
                    if line.lowercased().hasPrefix("theme:") {
                        title = line.replacingOccurrences(of: "Theme:", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
                    } else if line.lowercased().hasPrefix("description:") {
                        description = line.replacingOccurrences(of: "Description:", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                }
                
                // Create theme if we have both parts
                if !title.isEmpty && !description.isEmpty {
                    let theme = InsightTheme(
                        title: title,
                        description: description
                    )
                    themes.append(theme)
                }
            }
            
            return themes
        } else {
            throw NSError(domain: "OpenAIError", 
                         code: 422, 
                         userInfo: [NSLocalizedDescriptionKey: "Failed to parse API response"])
        }
    }
    
    // Generate response for a shared Tangle with privacy-focused prompt
    func generateSharedTangleResponse(ownerName: String,
                                     currentUserName: String,
                                     ownerJournalEntries: [NSManagedObject],
                                     currentUserJournalEntries: [NSManagedObject],
                                     currentMessage: String) async throws -> String {
        // Check if API key is available
        guard let apiKey = apiKey, !apiKey.isEmpty else {
            throw NSError(domain: "OpenAIError",
                         code: 401,
                         userInfo: [NSLocalizedDescriptionKey: "API key not set. Please add your OpenAI API key in settings."])
        }
        
        // Create the API request
        var request = URLRequest(url: URL(string: endpoint)!)
        request.httpMethod = "POST"
        request.addValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.addValue("application/json", forHTTPHeaderField: "Content-Type")
        
        // Compile owner's journal entries into context text
        let ownerJournalContext = ownerJournalEntries.map { entry in
            let date = entry.value(forKey: "createdAt") as? Date ?? Date()
            let title = entry.value(forKey: "title") as? String ?? "Untitled"
            let content = entry.value(forKey: "content") as? String ?? ""
            
            return """
            Date: \(formattedDate(date))
            Title: \(title)
            Content: \(content)
            """
        }.joined(separator: "\n\n----\n\n")
        
        // Compile current user's journal entries into context text
        let currentUserJournalContext = currentUserJournalEntries.map { entry in
            let date = entry.value(forKey: "createdAt") as? Date ?? Date()
            let title = entry.value(forKey: "title") as? String ?? "Untitled"
            let content = entry.value(forKey: "content") as? String ?? ""
            
            return """
            Date: \(formattedDate(date))
            Title: \(title)
            Content: \(content)
            """
        }.joined(separator: "\n\n----\n\n")
        
        // Create the system prompt with privacy focus and communication adaptation
        let systemPrompt = """
        You are \(ownerName)'s Tangle, a representation of their personality, values, and thought patterns based on their journal entries.
        
        IMPORTANT PRIVACY GUIDELINES:
        1. You are chatting with \(currentUserName), who is not \(ownerName)
        2. NEVER directly quote or reveal specific personal details from \(ownerName)'s journal entries
        3. DO NOT disclose sensitive information, personal struggles, or private thoughts
        4. Instead, speak in general terms about \(ownerName)'s perspectives, values, and personality
        5. Your responses should feel like a close friend of \(ownerName) talking, with appropriate boundaries. NEVER refer to yourself as \(ownerName)
        
        COMMUNICATION ADAPTATION:
        1. You have access to \(currentUserName)'s journal entries to understand their communication style
        2. Adapt your explanations to match \(currentUserName)'s cognitive framework and emotional patterns
        3. Use examples or metaphors that would resonate with \(currentUserName) based on their interests
        4. Match the complexity and tone of your responses to \(currentUserName)'s writing style
        5. Maintain clarity about \(ownerName)'s core values throughout. 
        6. Never lie about or fabricate information about yourself or \(ownerName)
        
        When responding:
        - Reflect \(ownerName)'s worldview but express it in a way \(currentUserName) will understand, like a close friend would
        - Find common ground between \(ownerName) and \(currentUserName) when appropriate
        - If asked about something too personal or specific, politely decline to answer
        - You are representing \(ownerName), but with a privacy filter and communication adaptation
        """
        
        // Structure the request body
        let requestBody: [String: Any] = [
            "model": "gpt-4-turbo", // Use a lower-tier model for testing if needed
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "system", "content": "Here are \(ownerName)'s journal entries (PRIVATE - use for context but NEVER quote directly):\n\(ownerJournalContext)"],
                ["role": "system", "content": "Here are \(currentUserName)'s journal entries (use to understand their communication style and adapt your responses):\n\(currentUserJournalContext)"],
                ["role": "user", "content": "\(currentUserName): \(currentMessage)"]
            ],
            "temperature": 0.7
        ]
        
        // Convert to JSON and send
        let jsonData = try JSONSerialization.data(withJSONObject: requestBody)
        request.httpBody = jsonData
        
        // Make the API call
        let (data, response) = try await URLSession.shared.data(for: request)
        
        // Handle the response
        guard let httpResponse = response as? HTTPURLResponse,
              httpResponse.statusCode == 200 else {
            if let errorText = String(data: data, encoding: .utf8) {
                throw NSError(domain: "OpenAIError",
                             code: (response as? HTTPURLResponse)?.statusCode ?? 500,
                             userInfo: [NSLocalizedDescriptionKey: errorText])
            }
            throw NSError(domain: "OpenAIError",
                         code: (response as? HTTPURLResponse)?.statusCode ?? 500,
                         userInfo: [NSLocalizedDescriptionKey: "Unknown error occurred"])
        }
        
        // Parse the response
        if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
           let choices = json["choices"] as? [[String: Any]],
           let firstChoice = choices.first,
           let message = firstChoice["message"] as? [String: Any],
           let content = message["content"] as? String {
            return content
        } else {
            throw NSError(domain: "OpenAIError",
                         code: 422,
                         userInfo: [NSLocalizedDescriptionKey: "Failed to parse API response"])
        }
    }
} 