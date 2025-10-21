//
//  APIService.swift
//  tangle
//
//  Created by Miles Goscha on 5/28/25.
//

import Foundation
import FirebaseAuth

class APIService: ObservableObject {
    
    // Vercel API URL
    private let baseURL = "https://vercel-qc59s6we6-miles-projects-c2a3bc13.vercel.app"
    
    // Main chat function - now calls Vercel instead of Firebase Functions
    func chat(messages: [[String: String]], tangleOwnerId: String?, systemPrompt: String? = nil) async throws -> (message: String, usage: [String: Any]?) {
        
        // Get authenticated user
        guard let currentUser = Auth.auth().currentUser else {
            print("API: No authenticated user found!")
            throw APIError.userNotAuthenticated
        }
        
        print("API: User authenticated with UID: \(currentUser.uid)")
        
        // Get fresh auth token
        let idToken: String
        do {
            idToken = try await currentUser.getIDToken(forcingRefresh: true)
            print("API: Successfully got auth token")
        } catch {
            print("API: Failed to get token: \(error)")
            throw APIError.authTokenFailed
        }
        
        // Prepare request data
        let requestData: [String: Any] = [
            "messages": messages,
            "tangleOwnerId": tangleOwnerId ?? "",
            "systemPrompt": systemPrompt ?? ""
        ]
        
        print("API: Calling chat endpoint with tangleOwnerId: \(tangleOwnerId ?? "nil")")
        
        // Create request
        guard let url = URL(string: "\(baseURL)/api/chat") else {
            throw APIError.invalidURL
        }
        
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(idToken)", forHTTPHeaderField: "Authorization")
        
        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: requestData)
        } catch {
            print("API: Failed to serialize request: \(error)")
            throw APIError.serializationFailed
        }
        
        // Make request
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            
            // Check HTTP status
            if let httpResponse = response as? HTTPURLResponse {
                print("API: HTTP Status: \(httpResponse.statusCode)")
                
                if httpResponse.statusCode != 200 {
                    if let errorMessage = String(data: data, encoding: .utf8) {
                        print("API: Error response: \(errorMessage)")
                    }
                    throw APIError.httpError(httpResponse.statusCode)
                }
            }
            
            // Parse response
            guard let result = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let message = result["message"] as? String else {
                print("API: Invalid response format")
                throw APIError.invalidResponse
            }
            
            let usage = result["usage"] as? [String: Any]
            print("API: Successfully got response")
            
            return (message: message, usage: usage)
            
        } catch {
            print("API: Network error: \(error)")
            throw error
        }
    }
    
    // Generate insights (reflections or themes)
    func generateInsights(type: String, userName: String) async throws -> [[String: Any]] {
        // Get authenticated user
        guard let currentUser = Auth.auth().currentUser else {
            print("API: No authenticated user found!")
            throw APIError.userNotAuthenticated
        }
        
        print("API: Generating \(type) for user: \(userName)")
        
        // Get fresh auth token
        let idToken: String
        do {
            idToken = try await currentUser.getIDToken(forcingRefresh: true)
            print("API: Successfully got auth token")
        } catch {
            print("API: Failed to get token: \(error)")
            throw APIError.authTokenFailed
        }
        
        // Prepare request data
        let requestData: [String: Any] = [
            "type": type,
            "userName": userName
        ]
        
        // Create request
        guard let url = URL(string: "\(baseURL)/api/insights") else {
            throw APIError.invalidURL
        }
        
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(idToken)", forHTTPHeaderField: "Authorization")
        
        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: requestData)
        } catch {
            print("API: Failed to serialize request: \(error)")
            throw APIError.serializationFailed
        }
        
        // Make request
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            
            // Check HTTP status
            if let httpResponse = response as? HTTPURLResponse {
                print("API: HTTP Status: \(httpResponse.statusCode)")
                
                if httpResponse.statusCode != 200 {
                    if let errorMessage = String(data: data, encoding: .utf8) {
                        print("API: Error response: \(errorMessage)")
                    }
                    throw APIError.httpError(httpResponse.statusCode)
                }
            }
            
            // Parse response
            guard let result = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let data = result["data"] as? [[String: Any]] else {
                print("API: Invalid response format")
                throw APIError.invalidResponse
            }
            
            print("API: Successfully got \(type) insights")
            
            return data
            
        } catch {
            print("API: Network error: \(error)")
            throw error
        }
    }

    // Health check for the API
    func healthCheck() async throws -> Bool {
        guard let url = URL(string: "\(baseURL)/api/health") else {
            throw APIError.invalidURL
        }
        
        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            let response = try JSONDecoder().decode(HealthResponse.self, from: data)
            return response.status == "healthy"
        } catch {
            print("Health check failed: \(error)")
            return false
        }
    }
    
    // Test journal entry fetching for debugging
    func testJournalFetch(targetUserId: String? = nil) async throws -> [String: Any] {
        // Get authenticated user
        guard let currentUser = Auth.auth().currentUser else {
            print("API: No authenticated user found!")
            throw APIError.userNotAuthenticated
        }
        
        print("API: Testing journal fetch...")
        
        // Get fresh auth token
        let idToken: String
        do {
            idToken = try await currentUser.getIDToken(forcingRefresh: true)
            print("API: Successfully got auth token")
        } catch {
            print("API: Failed to get token: \(error)")
            throw APIError.authTokenFailed
        }
        
        // Prepare request data
        var requestData: [String: Any] = [:]
        if let targetUserId = targetUserId {
            requestData["targetUserId"] = targetUserId
        }
        
        // Create request
        guard let url = URL(string: "\(baseURL)/api/test-journal-fetch") else {
            throw APIError.invalidURL
        }
        
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(idToken)", forHTTPHeaderField: "Authorization")
        
        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: requestData)
        } catch {
            print("API: Failed to serialize request: \(error)")
            throw APIError.serializationFailed
        }
        
        // Make request
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            
            // Check HTTP status
            if let httpResponse = response as? HTTPURLResponse {
                print("API: HTTP Status: \(httpResponse.statusCode)")
                
                if httpResponse.statusCode != 200 {
                    if let errorMessage = String(data: data, encoding: .utf8) {
                        print("API: Error response: \(errorMessage)")
                    }
                    throw APIError.httpError(httpResponse.statusCode)
                }
            }
            
            // Parse response
            guard let result = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                print("API: Invalid response format")
                throw APIError.invalidResponse
            }
            
            print("API: Successfully tested journal fetch")
            
            return result
            
        } catch {
            print("API: Network error: \(error)")
            throw error
        }
    }
}

// MARK: - Error Types
enum APIError: Error, LocalizedError {
    case userNotAuthenticated
    case authTokenFailed
    case invalidURL
    case serializationFailed
    case invalidResponse
    case httpError(Int)
    
    var errorDescription: String? {
        switch self {
        case .userNotAuthenticated:
            return "User not authenticated"
        case .authTokenFailed:
            return "Failed to get authentication token"
        case .invalidURL:
            return "Invalid API URL"
        case .serializationFailed:
            return "Failed to serialize request data"
        case .invalidResponse:
            return "Invalid response from server"
        case .httpError(let statusCode):
            return "HTTP error: \(statusCode)"
        }
    }
}

// MARK: - Response Types
struct HealthResponse: Codable {
    let status: String
    let timestamp: String
} 