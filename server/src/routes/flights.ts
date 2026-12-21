import type { FastifyPluginAsync } from 'fastify';
import { notImplemented } from '../errors.js';

export const flightsRoutes: FastifyPluginAsync = async (app) => {
  app.put('/flights/tracked', async () => {
    throw notImplemented();
  });
  app.get('/flights', async () => {
    throw notImplemented();
  });
};
