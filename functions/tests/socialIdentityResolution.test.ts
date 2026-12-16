import { describe, it, expect } from 'vitest';
import {
  resolveUserLookupKey,
} from '../src/modules/auth/index';

describe('Social Identity Resolution Helpers', () => {
  it('prioritizes normalized phone and falls back to verified email', () => {
    expect(resolveUserLookupKey({ phone: '+923081234567', email: 'a@b.com', isEmailVerified: true })).toEqual({
      by: 'phone',
      value: '+923081234567',
    });
    expect(resolveUserLookupKey({ phone: '', email: 'ali@gmail.com', isEmailVerified: true })).toEqual({
      by: 'email',
      value: 'ali@gmail.com',
    });
    expect(resolveUserLookupKey({ phone: '', email: 'ali@gmail.com', isEmailVerified: false })).toBeNull();
  });
});
