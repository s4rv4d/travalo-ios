import { buildApp, overpassUserAgent } from './app.js';
import { ConfigError, loadConfig } from './config.js';
import { amenityFetcher, amenityService } from './amenities.js';

let config;
try {
  config = loadConfig();
} catch (err) {
  console.error(err instanceof ConfigError ? `Configuration error: ${err.message}` : 'Configuration error.');
  process.exit(1);
}

const log = (line: string) => console.log(line);
// Toilets and bins: fetched from Overpass in the background (missing or week-old regions on start,
// then checked every 6 hours), served from the volume.
const amenities = amenityService({
  dataDir: config.dataDir,
  fetchRegion: amenityFetcher({ userAgent: overpassUserAgent(config.overpassContact), log }),
  log,
});
const app = buildApp({ config, log, amenities });

const shutdown = () => {
  app.close().finally(() => process.exit(0));
};
process.on('SIGTERM', shutdown);
process.on('SIGINT', shutdown);

app.listen({ port: config.port, host: '0.0.0.0' }).then(
  () => {
    console.log(JSON.stringify({ msg: 'listening', port: config.port }));
    amenities.start();
  },
  () => {
    console.error('Failed to start server.');
    process.exit(1);
  },
);
