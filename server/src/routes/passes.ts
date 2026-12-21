import type { FastifyPluginAsync } from 'fastify';
import { notImplemented } from '../errors.js';

export const passesRoutes: FastifyPluginAsync = async (app) => {
  app.post('/passes', async () => {
    throw notImplemented();
  });
};
