import { GoogleGenerativeAI } from '@google/generative-ai';
import pino from 'pino';

export const logger = pino({
  level: process.env.LOG_LEVEL || 'info',
  base: { service: 'swiftride-ai' },
});

export const AI_CONFIG = {
  MODEL_NAME: process.env.GEMINI_MODEL || 'gemini-2.5-flash',
  FALLBACK_MODEL_NAME: process.env.GEMINI_FALLBACK_MODEL || 'gemini-2.5-flash',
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
