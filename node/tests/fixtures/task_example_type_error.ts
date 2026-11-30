import { Session } from "@komira-ai/komira";

const n: number = "five";
const s = new Session();
console.log(n + 1, s.closed);

// A common-task example that does not type-check
// (node/docs/tasks/BUCK, `refuses_example_that_does_not_typecheck`).
