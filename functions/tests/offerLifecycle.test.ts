import { describe, it, expect } from 'vitest';
import { submitOffer } from '../src/modules/rides/submitOffer';
import { acceptOffer } from '../src/modules/rides/acceptOffer';
import { acceptPoolOffer } from '../src/modules/rides/acceptPoolOffer';

describe('Offer Lifecycle Cloud Functions Contract', () => {
  it('exports submitOffer, acceptOffer, and acceptPoolOffer callables', () => {
    expect(submitOffer).toBeDefined();
    expect(acceptOffer).toBeDefined();
    expect(acceptPoolOffer).toBeDefined();
  });
});
