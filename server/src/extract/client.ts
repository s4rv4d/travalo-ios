import Anthropic from '@anthropic-ai/sdk';
import { OUTPUT_SCHEMA, SYSTEM_PROMPT, userInstruction, wrapPastedText } from './prompt.js';

export type DocumentInput =
  | { kind: 'pdf'; data: Buffer; mediaType: 'application/pdf' }
  | { kind: 'image'; data: Buffer; mediaType: 'image/jpeg' | 'image/png' }
  | { kind: 'text'; text: string };

export interface ModelRequest {
  document: DocumentInput;
  homeZone?: string;
}

export interface ModelResult {
  /** The parsed JSON the model produced (validated and filtered by the server afterwards). */
  output: unknown;
  /** The model that actually served the request. */
  model: string;
}

/** Failures a model client may raise; the route maps them to HTTP. */
export class ExtractFailure extends Error {
  constructor(
    public readonly kind: 'unreadable' | 'timeout' | 'upstream',
    message: string,
    public readonly retryable = false,
  ) {
    super(message);
  }
}

/** The only thing the route needs from a model. Tests inject a fake. */
export interface ExtractClient {
  extract(req: ModelRequest, opts: { signal: AbortSignal; timeoutMs: number }): Promise<ModelResult>;
}

const FALLBACK_BETA = 'server-side-fallback-2026-07-01';

/** Real implementation over the official SDK (Messages API, structured outputs, streaming). */
export class AnthropicExtractClient implements ExtractClient {
  private readonly client: Anthropic;

  constructor(
    apiKey: string,
    private readonly model: string,
  ) {
    this.client = new Anthropic({ apiKey, maxRetries: 1 });
  }

  async extract(req: ModelRequest, opts: { signal: AbortSignal; timeoutMs: number }): Promise<ModelResult> {
    const doc = req.document;
    const content: Anthropic.Beta.BetaContentBlockParam[] = [];
    if (doc.kind === 'pdf') {
      content.push({ type: 'document', source: { type: 'base64', media_type: 'application/pdf', data: doc.data.toString('base64') } });
    } else if (doc.kind === 'image') {
      content.push({ type: 'image', source: { type: 'base64', media_type: doc.mediaType, data: doc.data.toString('base64') } });
    } else {
      content.push({ type: 'text', text: wrapPastedText(doc.text) });
    }
    content.push({ type: 'text', text: userInstruction({ kind: doc.kind, homeZone: req.homeZone }) });

    let message: Anthropic.Beta.BetaMessage;
    try {
      const stream = this.client.beta.messages.stream(
        {
          model: this.model,
          max_tokens: 64000,
          betas: [FALLBACK_BETA],
          fallbacks: 'default', // on a safety decline, the API re-runs the request on a fallback model
          thinking: { type: 'adaptive' },
          output_config: { effort: 'high', format: { type: 'json_schema', schema: OUTPUT_SCHEMA as unknown as Record<string, unknown> } },
          system: SYSTEM_PROMPT,
          messages: [{ role: 'user', content }],
        },
        { signal: opts.signal, timeout: opts.timeoutMs },
      );
      message = await stream.finalMessage();
    } catch (err) {
      throw mapSdkError(err);
    }

    if (message.stop_reason === 'refusal') throw new ExtractFailure('unreadable', 'The model declined to read this document.');
    if (message.stop_reason === 'max_tokens') throw new ExtractFailure('unreadable', 'The document produced more output than one extraction can hold.');
    const text = message.content
      .filter((b): b is Anthropic.Beta.BetaTextBlock => b.type === 'text')
      .map((b) => b.text)
      .join('');
    let output: unknown;
    try {
      output = JSON.parse(text);
    } catch {
      throw new ExtractFailure('upstream', 'The model returned malformed output.', true);
    }
    return { output, model: message.model };
  }
}

function mapSdkError(err: unknown): ExtractFailure {
  // Most specific first; APIConnectionTimeoutError and APIUserAbortError are APIError subclasses.
  if (err instanceof Anthropic.APIConnectionTimeoutError || err instanceof Anthropic.APIUserAbortError) {
    return new ExtractFailure('timeout', 'The model did not answer in time.', true);
  }
  if (err instanceof Anthropic.APIConnectionError) return new ExtractFailure('upstream', 'Could not reach the model.', true);
  if (err instanceof Anthropic.BadRequestError) return new ExtractFailure('unreadable', 'The document could not be read.');
  if (err instanceof Anthropic.AuthenticationError || err instanceof Anthropic.PermissionDeniedError) {
    return new ExtractFailure('upstream', 'The extraction service is misconfigured.', false);
  }
  if (err instanceof Anthropic.RateLimitError) return new ExtractFailure('upstream', 'The model is busy; try again shortly.', true);
  if (err instanceof Anthropic.APIError) return new ExtractFailure('upstream', 'The model returned an error.', true);
  return new ExtractFailure('upstream', 'The model call failed.', true);
}
