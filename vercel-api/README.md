# Tangle Vercel API

Clean, simple API for Tangle chat functionality using Vercel serverless functions.

## Setup

1. **Install Vercel CLI:**
   ```bash
   npm i -g vercel
   ```

2. **Deploy:**
   ```bash
   cd vercel-api
   vercel
   ```

3. **Set Environment Variables:**
   ```bash
   vercel env add OPENAI_API_KEY
   vercel env add FIREBASE_PROJECT_ID
   vercel env add FIREBASE_PRIVATE_KEY_ID
   vercel env add FIREBASE_PRIVATE_KEY
   vercel env add FIREBASE_CLIENT_EMAIL
   vercel env add FIREBASE_CLIENT_ID
   vercel env add FIREBASE_CLIENT_CERT_URL
   ```

## API Endpoints

- `POST /api/chat` - Main chat endpoint
  - Requires Firebase Auth Bearer token
  - Handles OpenAI integration and Firestore storage

## Benefits over Firebase Functions

- ✅ No Cloud Run complexity
- ✅ No CORS issues
- ✅ No invoker policies
- ✅ Automatic HTTPS
- ✅ Simple deployment
- ✅ Better error handling 