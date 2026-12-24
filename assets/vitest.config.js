import { configDefaults, defineConfig } from "vitest/config";

export default defineConfig({
  test: {
    environment: "jsdom",
    // Stryker's copies of the tests, left there while it runs or if it's killed.
    exclude: [...configDefaults.exclude, ".stryker-tmp/**"],
  },
});
