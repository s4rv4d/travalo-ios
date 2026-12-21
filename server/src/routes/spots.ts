import { createHash } from 'node:crypto';
import type { FastifyPluginAsync } from 'fastify';
import { AppError } from '../errors.js';
import { parseBBox, type BBox, type SpotService } from '../spots.js';

/**
 * GET <route>[?bbox=south,west,north,east]: the stored OpenStreetMap places for the trip's regions.
 * Never waits for Overpass; a region not fetched yet has `fetchedAt: null`.
 */
export const spotRoutes: (service: SpotService, route: string) => FastifyPluginAsync =
  (service, route) => async (app) => {
  app.get(route, async (req, reply) => {
    let bbox: BBox | undefined;
    try {
      bbox = parseBBox((req.query as { bbox?: unknown }).bbox);
    } catch {
      throw new AppError(400, 'invalid_bbox', 'bbox must be south,west,north,east in degrees.');
    }
    const body = JSON.stringify(await service.snapshot(bbox));
    const tag = createHash('sha256').update(body).digest('base64url').slice(0, 22);
    reply.header('etag', `"${tag}"`);
    reply.header('cache-control', 'private, max-age=3600');
    const inm = req.headers['if-none-match'];
    if (typeof inm === 'string' && inm.split(',').some((t) => t.trim().replace(/^W\//, '') === `"${tag}"`)) {
      return reply.code(304).send();
    }
    return reply.type('application/json').send(body);
  });
};
