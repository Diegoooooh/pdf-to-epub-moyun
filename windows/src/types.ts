export type BlockKind =
  | "paragraph"
  | "heading1"
  | "heading2"
  | "heading3"
  | "kaitiQuote"
  | "kaitiLetter"
  | "divider";

export interface ContentBlock {
  id: string;
  kind: BlockKind;
  text: string;
  sourcePage: number;
  isFromOCR: boolean;
}

export interface FootnoteItem {
  id: string;
  marker: string;
  text: string;
  sourcePage?: number;
}

export interface BookChapter {
  id: string;
  title: string;
  blocks: ContentBlock[];
  footnotes: FootnoteItem[];
}

export interface BookProject {
  id: string;
  title: string;
  author: string;
  publisher: string;
  language: "zh" | "en";
  isbn: string;
  sourcePath: string;
  pageCount: number;
  isVertical: boolean;
  isEnglish: boolean;
  detectFootnotes?: boolean;
  coverBase64?: string;
  description?: string;
  lastExportedEPUBPath?: string | null;
  chapters: BookChapter[];
}

export interface LibraryEntry {
  id: string;
  title: string;
  author: string;
  publisher: string;
  language: string;
  isbn: string;
  sourcePath: string;
  pageCount: number;
  chapterCount: number;
  isVertical: boolean;
  isStarred: boolean;
  folderID: string | null;
  coverBase64: string;
  description: string;
  lastExportedEPUBPath: string | null;
  updatedAt: number;
}

export interface BookFolder {
  id: string;
  name: string;
  color: string;
}

export interface APISettings {
  paddleApiUrl: string;
  paddleToken: string;
  paddleModel: string;
  paddleConcurrency: number;
  paddlePagesPerBatch: number;
  paddleBypassSystemProxy: boolean;
  llmProvider: "deepseek" | "gemini" | "openai";
  llmBaseUrl: string;
  llmApiKey: string;
  llmModel: string;
  llmBypassSystemProxy: boolean;
  llmConcurrency: number;
  llmPagesPerBatch: number;
  textPolishTokenMode: "minimalStructure" | "fullTextProofread";
  enableAutoTOCSplitting: boolean;
  enableOCRCorrection: boolean;
  enableFootnoteExtraction: boolean;
  enableKaitiDetection: boolean;
  enableClutterRemoval: boolean;
}

export interface TypesettingSettings {
  template: "academic" | "novel";
  paperTheme: "paper" | "sepia" | "night";
  fontSizePx: number;
  lineHeight: number;
  firstLineIndentEm: number;
  scriptMode: "original" | "simplified" | "traditional";
  isVertical: boolean;
  detectFootnotes: boolean;
  lockKaitiFont: boolean;
  customBodyFontPath: string;
  customKaitiFontPath: string;
}

export interface AppSettings {
  api: APISettings;
  typesetting: TypesettingSettings;
}

export interface QualityIssue {
  category: string;
  chapterID: string;
  blockID?: string;
  chapterTitle: string;
  page?: number;
  summary: string;
}

export interface ClutterCandidate {
  pattern: string;
  sample: string;
  count: number;
  reason: string;
}

export interface PipelineJobStatus {
  jobId: string;
  state: "running" | "paused" | "done" | "error";
  completedBatches: number;
  totalBatches: number;
  elapsedSec: number;
  cacheHitRate: number;
  statusText: string;
  logs: string[];
  project?: BookProject | null;
  error?: string | null;
}

export interface UpdateInfo {
  has_update: boolean;
  current_version: string;
  latest_version: string;
  release_notes: string;
  download_url: string;
  release_page_url: string;
  asset_name: string;
}
