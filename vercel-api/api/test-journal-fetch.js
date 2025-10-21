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

    const userId = decodedToken.uid;
    const { targetUserId } = req.body; // Optional: test fetching another user's entries

    const testUserId = targetUserId || userId;
    
    console.log(`Testing journal fetch for user: ${testUserId}`);

    // Fetch user's journal entries
    const journalSnapshot = await admin.firestore()
      .collection('users')
      .doc(testUserId)
      .collection('journalEntries')
      .orderBy('createdAt', 'desc')
      .limit(10)
      .get();

    const entries = journalSnapshot.docs.map(doc => {
      const data = doc.data();
      return {
        id: data.id,
        title: data.title || 'Untitled',
        content: data.content?.substring(0, 100) + '...', // Truncate for privacy
        createdAt: data.createdAt,
        userId: data.userId
      };
    });

    // Fetch user info
    const userDoc = await admin.firestore()
      .collection('users')
      .doc(testUserId)
      .get();

    const userName = userDoc.exists ? userDoc.data().name : 'Unknown User';

    return res.status(200).json({
      success: true,
      userId: testUserId,
      userName: userName,
      entriesFound: entries.length,
      entries: entries,
      message: `Successfully fetched ${entries.length} journal entries for ${userName}`
    });

  } catch (error) {
    console.error('Test API error:', error);
    return res.status(500).json({ 
      error: 'Failed to test journal fetch',
      details: error.message 
    });
  }
} 