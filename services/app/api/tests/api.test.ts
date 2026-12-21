import { describe, expect, it } from 'bun:test';
import server from '../src/index.js';

describe('api', () => {
  it('answers the health check', async () => {
    const response = await server.fetch(new Request('http://localhost/health'));
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ status: 'ok', service: 'api' });
  });
});
