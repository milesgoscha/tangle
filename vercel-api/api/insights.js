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
    const { type, userName } = req.body; // type can be 'reflections' or 'themes'

    console.log('Insights request:', { type, userName, userId });

    if (!type || !['reflections', 'themes'].includes(type)) {
      return res.status(400).json({ error: 'Invalid type. Must be "reflections" or "themes"' });
    }

    // Fetch journal entries for context
    let journalContext = '';
    try {
      const journalSnapshot = await admin.firestore()
        .collection('users')
        .doc(userId)
        .collection('journalEntries')
        .orderBy('createdAt', 'desc')
        .limit(20)
        .get();

      const entries = journalSnapshot.docs.map(doc => doc.data());
      journalContext = entries.map(entry => 
        `${new Date(entry.createdAt._seconds * 1000).toLocaleDateString()}: ${entry.title || 'Untitled'}\n${entry.content}`
      ).join('\n\n');

      if (!journalContext) {
        return res.status(400).json({ error: 'No journal entries found for insights generation' });
      }
    } catch (error) {
      console.error('Could not fetch journal context:', error);
      return res.status(500).json({ error: 'Failed to fetch journal entries' });
    }

    let systemPrompt, userPrompt, responseFormat;

    if (type === 'reflections') {
      systemPrompt = `You are an AI assistant that analyzes ${userName || 'User'}'s journal entries to provide brief, insightful reflections.

Based on the journal entries, generate 3 concise reflections that:
1. Identify key patterns or tendencies in their writing
2. Highlight personal growth or changes in perspective
3. Uncover underlying values or priorities

IMPORTANT: Keep each reflection to 2-3 sentences maximum. Be direct and impactful.
Address ${userName || 'User'} directly in a warm, personal tone.

Do not mention that you are an AI or that this is based on "analysis" - write as if you are simply stating observations.`;

      userPrompt = 'Generate 3 brief, impactful reflections (2-3 sentences each) based on my journal entries.';
      
    } else { // themes
      systemPrompt = `You are an AI assistant that analyzes ${userName || 'User'}'s journal entries to identify recurring themes and patterns.

Based on the journal entries, identify 2-3 meaningful themes that appear across multiple entries.
For each theme:
1. Create a concise, evocative title (3-5 words max)
2. Write a brief description (1-2 sentences only) that explains how this theme manifests

IMPORTANT: Keep descriptions very short and punchy. Be direct and insightful.

Format your response as:
Theme: [Title]
Description: [Description]

Do not mention that you are an AI or that this is based on "analysis" - write as if you are simply stating observations.`;

      userPrompt = 'Identify 2-3 meaningful themes with very brief descriptions (1-2 sentences each).';
    }

    // Create system message with context
    const systemMessage = {
      role: 'system',
      content: `${systemPrompt}\n\nJournal entries to analyze:\n${journalContext}`
    };

    const userMessage = {
      role: 'user',
      content: userPrompt
    };

    // Call OpenAI API
    const completion = await openai.chat.completions.create({
      model: 'gpt-4.1-mini-2025-04-14',
      messages: [systemMessage, userMessage],
      temperature: 0.7,
      max_tokens: 400, // Reduced from 1000 to encourage shorter responses
    });

    const responseContent = completion.choices[0].message.content;

    // Parse and structure the response
    let structuredData;
    
    if (type === 'reflections') {
      // Parse reflections (numbered list)
      const reflectionTexts = responseContent.split(/\d+\.\s+/)
        .map(text => text.trim())
        .filter(text => text.length > 0)
        .slice(0, 3); // Limit to 3 reflections

      structuredData = reflectionTexts.map((content, index) => ({
        id: `reflection-${Date.now()}-${index}`,
        content: content,
        date: new Date(Date.now() - (index * 2 * 24 * 60 * 60 * 1000)), // Space them out by 2 days
        createdAt: new Date()
      }));

    } else { // themes
      // Parse themes (format: "Theme: [Title]\nDescription: [Description]")
      var themes = [];
      
      // Split by double newlines to get theme blocks
      const themeBlocks = responseContent.split('\n\n');
      
      for (let block of themeBlocks) {
        const lines = block.split('\n');
        
        // Extract title and description
        let title = '';
        let description = '';
        
        for (let line of lines) {
          if (line.toLowerCase().startsWith('theme:')) {
            title = line.replace(/theme:\s*/i, '').trim();
          } else if (line.toLowerCase().startsWith('description:')) {
            description = line.replace(/description:\s*/i, '').trim();
          }
        }
        
        // Create theme if we have both parts
        if (title && description) {
          themes.push({
            id: `theme-${Date.now()}-${themes.length}`,
            title: title,
            description: description,
            createdAt: new Date()
          });
        }
      }
      
      structuredData = themes.slice(0, 3); // Limit to 3 themes max
    }

    // Save insights to Firestore user profile
    try {
      const userRef = admin.firestore().collection('users').doc(userId);
      
      // Get current insights
      const userDoc = await userRef.get();
      const userData = userDoc.data() || {};
      const currentInsights = userData.insights || {};
      
      // Update the specific type of insights
      currentInsights[type] = structuredData;
      currentInsights.lastUpdated = admin.firestore.FieldValue.serverTimestamp();
      
      // Save back to user document
      await userRef.set({
        insights: currentInsights
      }, { merge: true });

      console.log(`Saved ${type} insights for user ${userId}`);

    } catch (error) {
      console.error('Could not save insights to Firestore:', error);
      return res.status(500).json({ error: 'Failed to save insights' });
    }

    // Log usage
    try {
      await admin.firestore()
        .collection('usage')
        .add({
          userId: userId,
          timestamp: admin.firestore.FieldValue.serverTimestamp(),
          type: 'insights',
          insightType: type,
          model: 'gpt-4.1-mini-2025-04-14',
          promptTokens: completion.usage.prompt_tokens,
          completionTokens: completion.usage.completion_tokens,
          totalTokens: completion.usage.total_tokens,
        });
    } catch (error) {
      console.warn('Could not log usage:', error);
    }

    return res.status(200).json({
      type: type,
      data: structuredData,
      usage: completion.usage,
    });

  } catch (error) {
    console.error('Insights API error:', error);
    return res.status(500).json({ error: 'Failed to generate insights' });
  }
} 