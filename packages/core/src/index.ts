export {
  AxChannelError,
  interferenceNote,
  openAxChannel,
  watchInterference,
  type AxCall,
  type AxChannel,
  type Interference,
  type InterferenceWatch,
} from "./ax.js";
export { settleGroups, type SettledGroups, type UnsettledRow } from "./batch.js";
export { readPackageIdentity, type BuildInfo, type PackageIdentity } from "./build-info.js";
export { runStdioServer, type Era, type StdioServerOptions } from "./cli.js";
export {
  buildBaseDiagnostics,
  type BaseDiagnostics,
  type BaseDiagnosticsInput,
} from "./diagnostics.js";
export { extractCode, type CodeConfidence, type CodeMatch, type ExtractOptions } from "./codes.js";
export { writeConfinedFile, type ConfinedWrite } from "./confine.js";
export {
  BaseConfigSchema,
  parseBool,
  parseConfig,
  parseIntOpt,
  parseList,
  trimmed,
} from "./config.js";
export {
  addLocalDays,
  endOfLocalDay,
  parseBound,
  parseDate,
  startOfLocalDay,
  toLocalIso,
  type DateKind,
  type ParsedDate,
} from "./dates.js";
export {
  AppBusyError,
  AppleAutomationError,
  AppNotRunningError,
  IndexUnavailableError,
  InvalidDateError,
  OsascriptTimeoutError,
  PlatformError,
  PreconditionError,
  ProtocolError,
  SchemaDriftError,
  TccDeniedError,
  WritesDisabledError,
  type SurfaceContext,
} from "./errors.js";
export { withLazyTools, type LazyToolsOptions } from "./facade.js";
export { describeStore, inspectFile, type FileFacts, type StoreFacts } from "./fs.js";
export { ListenLedger, withListenLedger } from "./listens.js";
export { trimToolListing, withTrimmedListing } from "./listing.js";
export {
  createAppOpener,
  isPassive,
  OPENED_APP_LOG,
  passively,
  type AppOpener,
  type AppOpenerOptions,
  type AppState,
} from "./open-app.js";
export {
  assertStaticScript,
  createOsascriptRunner,
  mapOsaError,
  withBusyRetry,
  type ExecImpl,
  type JxaEnvelope,
  type Logger,
  type OsascriptOptions,
  type OsascriptRunner,
} from "./osascript.js";
export {
  promptArg,
  registerWorkflowPrompt,
  requiredPromptArg,
  type PromptContext,
  type WorkflowPrompt,
} from "./prompts.js";
export {
  describeAggregation,
  groupByArg,
  project,
  selectArg,
  type Aggregation,
  type Bucket,
  type Projected,
} from "./query.js";
export {
  registerSurfaceResources,
  RESOURCE_SCHEME,
  surfaceUri,
  type ResourceReader,
  type SurfaceResourceOptions,
} from "./resources.js";
export {
  columnsOf,
  CORE_DATA_EPOCH_OFFSET,
  detectEpoch,
  type Epoch,
  fingerprintSchema,
  tableMap,
} from "./schema.js";
export {
  escapeLike,
  likeContains,
  openReadOnly,
  registerCaseFold,
  toFileUri,
  type OpenedStore,
  type OpenOptions,
  type ReadOnlyMode,
} from "./sqlite.js";
export {
  openStoreLane,
  StoreLaneError,
  type StoreLane,
  type StoreLaneOptions,
} from "./store-lane.js";
export {
  compact,
  confirmArg,
  fail,
  limitArg,
  ok,
  okText,
  resolveLimit,
  toFailure,
  wrap,
  wrapResult,
  type ToolResult,
} from "./tools.js";
export { createWatches, type WatchesOptions } from "./watch-resources.js";
export { registerEvents, type EventsOptions } from "./event-handlers.js";
export {
  decodeCursor,
  encodeCursor,
  EVENTS_ERRORS,
  EVENTS_EXTENSION_ID,
  isoMs,
  occurrenceTimestamp,
  parseSenderArgs,
  resolveStart,
  scanEvents,
  type EventDescriptor,
  type EventOccurrence,
  type EventTypeAdapter,
  type ScanResult,
  type SenderArgs,
} from "./events.js";
export {
  fileIdentity,
  fileTrigger,
  matchesSender,
  type FilterNoun,
  normalizeFilter,
  sameFile,
  watchUri,
  WatchRegistry,
  type ArrivalRow,
  type ArrivalSource,
  type FileIdentity,
  type TriggerOptions,
  type Watch,
  type WatchFilter,
  type WatchRead,
  type WatchRegistryOptions,
} from "./watches.js";
