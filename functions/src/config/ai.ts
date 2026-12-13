import { GoogleGenerativeAI } from '@google/generative-ai';
import { VertexAI } from '@google-cloud/vertexai';
import pino from 'pino';

export const logger = pino({
  level: process.env.LOG_LEVEL || 'info',
  base: { service: 'swiftride-ai' },
});

export const AI_CONFIG = {
  GCP_PROJECT_ID: process.env.GCLOUD_PROJECT || process.env.GCP_PROJECT || 'swift-ride-5ab75',
  VERTEX_LOCATION: process.env.VERTEX_LOCATION || 'global',
  MODEL_NAME: process.env.VERTEX_AI_MODEL || process.env.GEMINI_MODEL || 'gemini-4-hydrogen',
  FALLBACK_MODEL_NAME: process.env.GEMINI_FALLBACK_MODEL || 'gemini-4-neon',
  FALLBACK_MODELS: Array.from(
    new Set([
      process.env.VERTEX_AI_MODEL || process.env.GEMINI_MODEL || 'gemini-4-hydrogen',
      'gemini-4-hydrogen',
      'gemini-4-neon',
      'gemini-4-carbon',
    ])
  ),
  FINETUNED_CNIC_MODEL: process.env.FINETUNED_CNIC_MODEL || '',
  CNIC_DETECTOR_URL:
    process.env.CNIC_DETECTOR_URL ||
    'https://cnic-detector-113634488038.us-central1.run.app',
  MAX_OUTPUT_TOKENS_CHAT: 256,
  MAX_OUTPUT_TOKENS_INSIGHT: 512,
  TEMPERATURE: 0.7,
  CACHE_TTL_HOURS: 24,
  RATE_LIMITS: {
    CHAT_PER_HOUR: 20,
    INSIGHTS_PER_DAY: 10,
  },
};

export function resolveCnicModelName(override?: string): string {
  const custom = (override ?? AI_CONFIG.FINETUNED_CNIC_MODEL).trim();
  return custom.length > 0 ? custom : AI_CONFIG.MODEL_NAME;
}

let genAIClient: GoogleGenerativeAI | null = null;
let vertexAIClient: VertexAI | null = null;

export function getVertexAIClient(): VertexAI {
  if (!vertexAIClient) {
    vertexAIClient = new VertexAI({
      project: AI_CONFIG.GCP_PROJECT_ID,
      location: AI_CONFIG.VERTEX_LOCATION,
      ...(AI_CONFIG.VERTEX_LOCATION === 'global'
        ? { apiEndpoint: 'aiplatform.googleapis.com' }
        : {}),
    });
  }
  return vertexAIClient;
}

export function getGeminiClient(): GoogleGenerativeAI {
  if (!genAIClient) {
    const apiKey = process.env.GEMINI_API_KEY || 'AIzaSy_placeholder_key_for_testing';
    genAIClient = new GoogleGenerativeAI(apiKey);
  }
  return genAIClient;
}

export function getGeminiModel(customMaxTokens?: number, systemInstruction?: string) {
  const client = getGeminiClient();
  return client.getGenerativeModel({
    model: AI_CONFIG.MODEL_NAME,
    systemInstruction,
    generationConfig: {
      maxOutputTokens: customMaxTokens || AI_CONFIG.MAX_OUTPUT_TOKENS_INSIGHT,
      temperature: AI_CONFIG.TEMPERATURE,
    },
  });
}
