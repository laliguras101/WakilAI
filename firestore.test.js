const {
  initializeTestEnvironment,
  assertFails,
  assertSucceeds,
} = require("@firebase/rules-unit-testing");
const { test, before, after, beforeEach } = require("node:test");
const fs = require("node:fs");

let testEnv;
const PROJECT_ID = process.env.GCP_PROJECT || "demo-no-project";
const ALICE_UID = "kiran_sharma_123";
const BOB_UID = "aarav_sharma_456";

const [emulatorHost, emulatorPortStr] = (
  process.env.FIRESTORE_EMULATOR_HOST || "127.0.0.1:8085"
).split(":");
const emulatorPort = parseInt(emulatorPortStr, 10);

before(async () => {
  const rules = fs.readFileSync("./firestore.rules", "utf8");
  testEnv = await initializeTestEnvironment({
    projectId: PROJECT_ID,
    firestore: {
      rules,
      host: emulatorHost,
      port: emulatorPort,
    },
  });
});

after(async () => {
  if (testEnv) {
    await testEnv.cleanup();
  }
});

beforeEach(async () => {
  if (testEnv) {
    await testEnv.clearFirestore();
  }
});

test("Unauthenticated user: denied all reads and writes across Wakil collections", async () => {
  const unauthDb = testEnv.unauthenticatedContext().firestore();
  const ts = new Date(Date.now() - 1000);

  await assertFails(unauthDb.collection(`users/${ALICE_UID}/chats`).get());
  await assertFails(
    unauthDb.collection(`users/${ALICE_UID}/chats`).doc("chat_1").set({
      userId: ALICE_UID,
      title: "Tenant Rights",
      lastMessage: "Sec 391",
      pinned: true,
      language: "EN",
      createdAt: ts,
      updatedAt: ts,
    })
  );
  await assertFails(unauthDb.collection(`users/${ALICE_UID}/documents`).get());
  await assertFails(unauthDb.collection(`users/${ALICE_UID}/corpus`).get());
});
