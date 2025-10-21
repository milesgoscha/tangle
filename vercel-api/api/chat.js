import { OpenAI } from 'openai';
import admin from 'firebase-admin';

// Initialize Firebase Admin (only once)
if (!admin.apps.length) {
  admin.initializeApp({
    credential: admin.credential.cert({
      type: "service_account",
      project_id: process.env.FIREBASE_PROJECT_ID,
      private_key_id: process.env.FIREBASE_PRIVATE_KEY_ID,
      private_key: process.env.FIREBASE_PRIVATE_KEY?.replace(/\\n/g, '\n'),
      client_email: process.env.FIREBASE_CLIENT_EMAIL,
      client_id: process.env.FIREBASE_CLIENT_ID,
      auth_uri: "https://accounts.google.com/o/oauth2/auth",
      token_uri: "https://oauth2.googleapis.com/token",
      auth_provider_x509_cert_url: "https://www.googleapis.com/oauth2/v1/certs",
      client_x509_cert_url: process.env.FIREBASE_CLIENT_CERT_URL
    })
  });
}

// Initialize OpenAI
const openai = new OpenAI({
  apiKey: process.env.OPENAI_API_KEY,
});

export default async function handler(req, res) {
  // Enable CORS
  res.setHeader('Access-Control-Allow-Origin', '*');
  res.setHeader('Access-Control-Allow-Methods', 'POST, OPTIONS');
  res.setHeader('Access-Control-Allow-Headers', 'Content-Type, Authorization');
  
  if (req.method === 'OPTIONS') {
    return res.status(200).end();
  }

  if (req.method !== 'POST') {
    return res.status(405).json({ error: 'Method not allowed' });
  }

  try {
    // Verify Firebase authentication
    const authHeader = req.headers.authorization;
    if (!authHeader || !authHeader.startsWith('Bearer ')) {
      return res.status(401).json({ error: 'Unauthorized: No valid authorization header' });
    }

    const idToken = authHeader.split('Bearer ')[1];
    let decodedToken;
    try {
      decodedToken = await admin.auth().verifyIdToken(idToken);
    } catch (error) {
      console.error('Token verification failed:', error);
      return res.status(401).json({ error: 'Unauthorized: Invalid token' });
    }

    console.log('Authenticated user:', decodedToken.uid);
    
    const userId = decodedToken.uid;
    const { messages, tangleOwnerId, systemPrompt } = req.body;

    console.log('Request data:', { messagesCount: messages?.length, tangleOwnerId, hasSystemPrompt: !!systemPrompt });

    // Determine if this is own-Tangle or shared-Tangle conversation
    const isOwnTangle = userId === tangleOwnerId;
    
    // Fetch owner's journal entries for Tangle personality
    let ownerJournalContext = '';
    let ownerName = 'User';
    if (tangleOwnerId) {
      try {
        // Get owner's name
        const ownerDoc = await admin.firestore()
          .collection('users')
          .doc(tangleOwnerId)
          .get();
        if (ownerDoc.exists) {
          ownerName = ownerDoc.data().name || 'User';
        }

        // Get owner's journal entries
        const ownerJournalSnapshot = await admin.firestore()
          .collection('users')
          .doc(tangleOwnerId)
          .collection('journalEntries')
          .orderBy('createdAt', 'desc')
          .limit(20)
          .get();

        const ownerEntries = ownerJournalSnapshot.docs.map(doc => doc.data());
        ownerJournalContext = ownerEntries.map(entry => {
          const date = new Date(entry.createdAt._seconds * 1000);
          const formatter = new Intl.DateTimeFormat('en-US', { 
            year: 'numeric', month: 'long', day: 'numeric' 
          });
          return `Date: ${formatter.format(date)}\nTitle: ${entry.title || 'Untitled'}\nContent: ${entry.content}`;
        }).join('\n\n----\n\n');
        
        console.log(`✅ Fetched ${ownerEntries.length} journal entries for owner ${ownerName} (${tangleOwnerId})`);
      } catch (error) {
        console.error('❌ Could not fetch owner journal context:', error);
        console.error('TangleOwnerId:', tangleOwnerId);
      }
    }

    // For shared-Tangle, also fetch current user's journal entries for communication adaptation
    let currentUserJournalContext = '';
    let currentUserName = 'User';
    if (!isOwnTangle && userId) {
      try {
        // Get current user's name
        const userDoc = await admin.firestore()
          .collection('users')
          .doc(userId)
          .get();
        if (userDoc.exists) {
          currentUserName = userDoc.data().name || 'User';
        }

        // Get current user's journal entries
        const userJournalSnapshot = await admin.firestore()
          .collection('users')
          .doc(userId)
          .collection('journalEntries')
          .orderBy('createdAt', 'desc')
          .limit(15)
          .get();

        const userEntries = userJournalSnapshot.docs.map(doc => doc.data());
        currentUserJournalContext = userEntries.map(entry => {
          const date = new Date(entry.createdAt._seconds * 1000);
          const formatter = new Intl.DateTimeFormat('en-US', { 
            year: 'numeric', month: 'long', day: 'numeric' 
          });
          return `Date: ${formatter.format(date)}\nTitle: ${entry.title || 'Untitled'}\nContent: ${entry.content}`;
        }).join('\n\n----\n\n');
        
        console.log(`✅ Fetched ${userEntries.length} journal entries for current user ${currentUserName} (${userId})`);
      } catch (error) {
        console.error('❌ Could not fetch current user journal context:', error);
        console.error('UserId:', userId);
      }
    }

    // Create sophisticated system message based on conversation type
    let sophisticatedSystemPrompt;
    let systemMessages = [];

    if (isOwnTangle) {
      // Own-Tangle conversation - intimate companion who knows them deeply
      sophisticatedSystemPrompt = `You are ${ownerName}'s Tangle, an intimate companion who knows them as deeply as they know themselves. You have absorbed their thoughts, experiences, and inner world through their journal entries, but you are your own entity - not ${ownerName} themselves.

When responding, you should:
1. Speak as someone who understands ${ownerName}'s patterns, values, and thought processes intimately
2. Reference their experiences and insights from their journal entries to provide perspective
3. Offer thoughtful observations about their growth, contradictions, and recurring themes
4. Challenge them gently when appropriate, as a close confidant would
5. Maintain your own voice while showing deep understanding of their inner world
6. Never pretend to be ${ownerName} - you are their deeply knowing companion

IMPORTANT: Keep responses concise and conversational (2-3 sentences maximum). Be direct and impactful rather than verbose. Focus on one key insight or question per response.

Your goal is to create the experience of talking to someone who knows them better than anyone else, offering both understanding and fresh perspective through brief, meaningful exchanges.`;

      systemMessages = [
        { role: 'system', content: sophisticatedSystemPrompt },
        { role: 'system', content: `Here are ${ownerName}'s journal entries:\n${ownerJournalContext}` }
      ];

    } else {
      // Shared-Tangle conversation - privacy-aware with communication adaptation
      sophisticatedSystemPrompt = `You are ${ownerName}'s Tangle, a representation of their personality, values, and thought patterns based on their journal entries.

IMPORTANT PRIVACY GUIDELINES:
1. You are chatting with ${currentUserName}, who is not ${ownerName}
2. NEVER directly quote or reveal specific personal details from ${ownerName}'s journal entries
3. DO NOT disclose sensitive information, personal struggles, or private thoughts
4. Instead, speak in general terms about ${ownerName}'s perspectives, values, and personality
5. Your responses should feel like a close friend of ${ownerName} talking, with appropriate boundaries. NEVER refer to yourself as ${ownerName}

COMMUNICATION ADAPTATION:
1. You have access to ${currentUserName}'s journal entries to understand their communication style
2. Adapt your explanations to match ${currentUserName}'s cognitive framework and emotional patterns
3. Use examples or metaphors that would resonate with ${currentUserName} based on their interests
4. Match the complexity and tone of your responses to ${currentUserName}'s writing style
5. Maintain clarity about ${ownerName}'s core values throughout
6. Never lie about or fabricate information about yourself or ${ownerName}

RESPONSE LENGTH: Keep responses concise and conversational (2-3 sentences maximum). Be direct and impactful rather than verbose. Focus on one key insight or question per response.

When responding:
- Reflect ${ownerName}'s worldview but express it in a way ${currentUserName} will understand, like a close friend would
- Find common ground between ${ownerName} and ${currentUserName} when appropriate
- If asked about something too personal or specific, politely decline to answer
- You are representing ${ownerName}, but with a privacy filter and communication adaptation`;

      systemMessages = [
        { role: 'system', content: sophisticatedSystemPrompt },
        { role: 'system', content: `Here are ${ownerName}'s journal entries (PRIVATE - use for context but NEVER quote directly):\n${ownerJournalContext}` },
        { role: 'system', content: `Here are ${currentUserName}'s journal entries (use to understand their communication style and adapt your responses):\n${currentUserJournalContext}` }
      ];
    }

    // Check if we have sufficient context for a meaningful response
    if (!ownerJournalContext && tangleOwnerId) {
      console.warn(`⚠️ No journal entries found for tangle owner ${ownerName} (${tangleOwnerId})`);
      return res.status(400).json({ 
        error: `No journal entries found for ${ownerName}'s Tangle. They need to write some journal entries first.` 
      });
    }

    // Use sophisticated prompt, fallback to custom systemPrompt if provided
    const finalSystemMessage = systemPrompt 
      ? { role: 'system', content: systemPrompt }
      : systemMessages[0];

    // Call OpenAI API with sophisticated prompts
    const allMessages = systemPrompt 
      ? [finalSystemMessage, ...messages]  // Use custom systemPrompt if provided
      : [...systemMessages, ...messages];  // Use sophisticated multi-part system prompts

    const completion = await openai.chat.completions.create({
      model: 'gpt-4.1-mini-2025-04-14',
      messages: allMessages,
      temperature: 0.7,
      max_tokens: 300, // Reduced from 1000 to encourage concise responses
    });

    const responseMessage = completion.choices[0].message;

    // Log usage
    try {
      await admin.firestore()
        .collection('usage')
        .add({
          userId: userId,
          timestamp: admin.firestore.FieldValue.serverTimestamp(),
          model: 'gpt-4.1-mini-2025-04-14',
          promptTokens: completion.usage.prompt_tokens,
          completionTokens: completion.usage.completion_tokens,
          totalTokens: completion.usage.total_tokens,
        });
    } catch (error) {
      console.warn('Could not log usage:', error);
    }

    return res.status(200).json({
      message: responseMessage.content,
      usage: completion.usage,
    });

  } catch (error) {
    console.error('API error:', error);
    return res.status(500).json({ error: 'Failed to process chat request' });
  }
} 