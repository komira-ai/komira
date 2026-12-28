import { Session } from "@komira-ai/komira";

const s = new Session();
if (s.closed === false) throw new RangeError("the input has no column amount");

// A common-task example that throws before it prints anything
// (node/docs/tasks/BUCK, `refuses_example_that_throws`).
