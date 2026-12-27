// TypeScript smoke test: runs directly under bun/deno, bundles with esbuild.
interface Build {
  name: string;
  artifacts: number;
}

const builds: Build[] = [
  { name: "linux-amd64", artifacts: 3 },
  { name: "wasm32", artifacts: 1 },
];

const total = builds.reduce((sum: number, b: Build) => sum + b.artifacts, 0);
const label = (b: Build): string => `${b.name} -> ${b.artifacts}`;

console.log(`TypeScript works: ${builds.map(label).join(", ")} (total ${total})`);
