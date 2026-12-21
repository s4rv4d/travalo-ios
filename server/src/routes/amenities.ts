import type { FastifyPluginAsync } from 'fastify';
import type { SpotService } from '../spots.js';
import { spotRoutes } from './spots.js';

/**
 * GET /v1/amenities[?bbox=south,west,north,east]: the stored OpenStreetMap public toilets and
 * rubbish bins for the trip's regions (the spots' tags are the amenity tags).
 */
export const amenitiesRoutes: (service: SpotService) => FastifyPluginAsync = (service) =>
  spotRoutes(service, '/amenities');
