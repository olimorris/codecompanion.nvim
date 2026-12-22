import { joinURL, withoutTrailingSlash } from "ufo";
import { defineConfig } from "vitepress";
import { execSync } from "node:child_process";
import { withMermaid } from "vitepress-plugin-mermaid";
import llmstxt from "vitepress-plugin-llms";
import { copyOrDownloadAsMarkdownButtons } from "vitepress-plugin-llms";

const inProd = process.env.NODE_ENV === "production";

let version = "Main";
if (inProd) {
  try {
    version = execSync("git describe --tags --abbrev=0", {
      encoding: "utf-8",
    }).trim();
  } catch (error) {
    console.warn("Failed to get git version, using default.");
  }
}

const siteUrl = "https://codecompanion.olimorris.dev";

const baseHeaders = [
  ["meta", { name: "twitter:site", content: "@olimorris_" }],
  ["meta", { name: "twitter:card", content: "summary_large_image" }],
  [
    "meta",
    {
      name: "twitter:image:src",
      content: siteUrl + "/assets/images/social_banner.png",
    },
  ],
  [
    "meta",
    {
      property: "og:image",
      content: siteUrl + "/assets/images/social_banner.png",
    },
  ],
  [
    "meta",
    {
      name: "twitter:image",
      content: siteUrl + "/assets/images/social_banner.png",
    },
  ],
  ["meta", { property: "og:image:width", content: "1280" }],
  ["meta", { property: "og:image:height", content: "640" }],
  ["meta", { property: "og:image:type", content: "image/png" }],
  [
    "meta",
    { property: "og:site_name", content: "CodeCompanion.nvim Documentation" },
  ],
  ["meta", { property: "og:type", content: "website" }],
  [
    "link",
    {
      rel: "sitemap",
      type: "application/xml",
      title: "Sitemap",
      href: siteUrl + "/sitemap.xml",
    },
  ],
  ["link", { rel: "icon", type: "image/png", href: "/favicon.png" }],
  [
    "script",
    { type: "application/ld+json" },
    JSON.stringify({
      "@context": "https://schema.org",
      "@graph": [
        {
          "@type": "WebSite",
          name: "CodeCompanion.nvim",
          url: siteUrl,
        },
        {
          "@type": "SoftwareApplication",
          name: "CodeCompanion.nvim",
          description:
            "AI coding, Vim style. CodeCompanion is a plugin which enables you to code with AI, using LLMs and agents, in Neovim.",
          applicationCategory: "DeveloperApplication",
          operatingSystem: "Linux, macOS, Windows",
          url: siteUrl,
          downloadUrl: "https://github.com/olimorris/codecompanion.nvim",
          author: {
            "@type": "Person",
            name: "Oli Morris",
            url: "https://github.com/olimorris",
          },
          offers: {
            "@type": "Offer",
            price: "0",
            priceCurrency: "USD",
          },
        },
      ],
    }),
  ],
];

const umamiScript = [
  "script",
  {
    defer: "true",
    src: "https://stats.olimorris.dev/script.js",
    "data-website-id": "bd6f6b18-0ba4-423c-9593-7cc8f4c0b9e3",
    "data-domains": new URL(siteUrl).hostname,
  },
];
const headers = inProd ? [...baseHeaders, umamiScript] : baseHeaders;

// https://vitepress.dev/reference/site-config
export default withMermaid(
  defineConfig({
    vite: {
      plugins: [llmstxt()],
    },
    markdown: {
      config(md) {
        md.use(copyOrDownloadAsMarkdownButtons);
      },
    },
    mermaid: {
      securityLevel: "loose", // Allows more flexibility
      theme: "base", // Use base theme to allow CSS variables to take effect
    },
    // optionally set additional config for plugin itself with MermaidPluginConfig
    title: "CodeCompanion.nvim",
    description:
      "AI coding, Vim style. CodeCompanion is a plugin which enables you to code with AI, using LLMs and agents, in Neovim.",
    lang: "en",
    cleanUrls: true,
    head: headers,
    sitemap: {
      hostname: siteUrl,
    },
    themeConfig: {
      lastUpdated: {
        formatOptions: {
          dateStyle: "medium",
        },
      },

      outline: "deep",

      logo: "https://github.com/user-attachments/assets/7083eeb1-2f6c-4cf6-82ff-bc3171cab801",
      nav: [
        {
          text: `${version}`,
          items: [
            {
              text: "Changelog",
              link: "https://github.com/olimorris/codecompanion.nvim/blob/main/CHANGELOG.md",
            },
            {
              text: "Contributing",
              link: "https://github.com/olimorris/codecompanion.nvim/blob/main/CONTRIBUTING.md",
            },
          ],
        },
      ],

      sidebar: [
        { text: "Introduction", link: "/" },
        { text: "Installation", link: "/installation" },
        { text: "Getting Started", link: "/getting-started" },
        {
          text: "Guides",
          collapsed: false,
          items: [
            { text: "Choosing an Adapter", link: "/guides/choosing-an-adapter" },
            { text: "Coding with an Agent", link: "/guides/coding-with-an-agent" },
            { text: "Customising the Chat Experience", link: "/guides/customising-the-chat-experience" },
            { text: "Running Local Models", link: "/guides/running-local-models" },
            {
              text: "OpenAI-Compatible Providers",
              link: "/guides/openai-compatible-providers",
            },
            { text: "Tool Approvals", link: "/guides/tool-approvals" },
            { text: "Reviewing Changes", link: "/guides/reviewing-changes" },
            { text: "Web Search", link: "/guides/web-search" },
            {
              text: "Sharing Rules and Skills",
              link: "/guides/sharing-rules-and-skills",
            },
            { text: "Background Model", link: "/guides/background-model" },
          ],
        },
        {
          text: "Usage",
          collapsed: true,
          items: [
            { text: "Action Palette", link: "/usage/action-palette" },
            {
              text: "Chat Buffer",
              link: "/usage/chat-buffer/",
              collapsed: true,
              items: [
                {
                  text: "Agents and Tools",
                  link: "/usage/chat-buffer/agents-tools",
                },
                {
                  text: "Editor Context",
                  link: "/usage/chat-buffer/editor-context",
                },
                { text: "Rules", link: "/usage/chat-buffer/rules" },
                { text: "Skills", link: "/usage/chat-buffer/skills" },
                {
                  text: "Slash Commands",
                  link: "/usage/chat-buffer/slash-commands",
                },
              ],
            },
            { text: "CLI", link: "/usage/cli" },
            { text: "Code Review", link: "/usage/code-review" },
            { text: "Inline", link: "/usage/inline" },
            { text: "Prompt Library", link: "/usage/prompt-library" },
            { text: "Workflows", link: "/usage/workflows" },
            { text: "UI", link: "/usage/ui" },
          ],
        },
        {
          text: "Configuration",
          collapsed: true,
          items: [
            { text: "Action Palette", link: "/configuration/action-palette" },
            { text: "Adapters - ACP", link: "/configuration/adapters-acp" },
            { text: "Adapters - HTTP", link: "/configuration/adapters-http" },
            {
              text: "Chat Buffer",
              link: "/configuration/chat-buffer",
              collapsed: true,
              items: [
                { text: "Callbacks", link: "/configuration/callbacks" },
                {
                  text: "Context Management",
                  link: "/configuration/context-management",
                },
                { text: "Diff", link: "/configuration/diff" },
                { text: "Sessions", link: "/configuration/sessions" },
                { text: "Tools", link: "/configuration/tools" },
                { text: "UI", link: "/configuration/ui" },
              ],
            },
            { text: "CLI", link: "/configuration/cli" },
            { text: "Code Review", link: "/configuration/code-review" },
            { text: "Extensions", link: "/configuration/extensions" },
            { text: "Inline", link: "/configuration/inline" },
            { text: "MCP", link: "/configuration/mcp" },
            { text: "Prompt Library", link: "/configuration/prompt-library" },
            { text: "Rules", link: "/configuration/rules" },
            { text: "Skills", link: "/configuration/skills" },
            { text: "System Prompt", link: "/configuration/system-prompt" },
            { text: "Other Options", link: "/configuration/others" },
          ],
        },
        {
          text: "Extending",
          collapsed: true,
          items: [
            { text: "Adapters", link: "/extending/adapters" },
            {
              text: "Agentic Workflows",
              link: "/extending/agentic-workflows",
            },
            { text: "Extensions", link: "/extending/extensions" },
            { text: "Rules Parsers", link: "/extending/parsers" },
            { text: "Tools", link: "/extending/tools" },
            { text: "UI", link: "/extending/ui" },
          ],
        },
        {
          text: "Reference",
          collapsed: true,
          items: [
            { text: "Commands", link: "/commands" },
            { text: "Keymaps", link: "/keymaps" },
            { text: "Events", link: "/usage/events" },
            { text: "Architecture", link: "/architecture" },
            {
              text: "Agent Client Protocol (ACP)",
              link: "/agent-client-protocol",
            },
            {
              text: "Model Context Protocol (MCP)",
              link: "/model-context-protocol",
            },
            { text: "Integrations", link: "/integrations" },
            { text: "Upgrading", link: "/configuration/upgrading" },
            { text: "Troubleshooting", link: "/troubleshooting" },
          ],
        },
      ],

      editLink: {
        pattern:
          "https://github.com/olimorris/codecompanion.nvim/edit/main/doc/:path",
        text: "Edit this page on GitHub",
      },

      footer: {
        message: "Released under the Apache-2.0 License.",
        copyright: "Copyright © 2024-present Oli Morris",
      },

      socialLinks: [
        {
          icon: "github",
          link: "https://github.com/olimorris/codecompanion.nvim",
        },
      ],

      search: { provider: "local" },
    },
    transformPageData: (page, { siteConfig }) => {
      page.frontmatter = page.frontmatter || {};

      // Initialize the `head` frontmatter if it doesn't exist.
      page.frontmatter.head ??= [];

      const title =
        (page.frontmatter.title || page.title) + " | " + siteConfig.site.title;
      const description =
        page.frontmatter.description ||
        page.description ||
        siteConfig.site.description;
      const url = joinURL(
        siteUrl,
        withoutTrailingSlash(page.filePath.replace(/(index)?\.md$/, "")),
      );

      page.frontmatter.head.push(
        [
          "meta",
          {
            property: "og:title",
            content: title,
          },
        ],
        [
          "meta",
          {
            name: "twitter:title",
            content: title,
          },
        ],
        [
          "meta",
          {
            property: "og:description",
            content: description,
          },
        ],
        [
          "meta",
          {
            name: "twitter:description",
            content: description,
          },
        ],
        [
          "link",
          {
            rel: "canonical",
            href: url,
          },
        ],
        [
          "meta",
          {
            property: "og:url",
            content: url,
          },
        ],
      );
    },
  }),
);
