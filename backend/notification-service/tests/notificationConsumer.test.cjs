require("ts-node/register");

const { test } = require("node:test");
const assert = require("node:assert/strict");

const { notificationService } = require("../src/services/notificationService");
const { handleNotificationMessage } = require("../src/kafka/notificationConsumer");

function withCreate(impl, fn) {
  const original = notificationService.create;
  notificationService.create = impl;
  return fn().finally(() => { notificationService.create = original; });
}

const valid = {
  userId: "user-1",
  bookingId: "booking-1",
  channel: "EMAIL",
  title: "Booking confirmed",
  message: "Your booking booking-1 has been confirmed.",
  recipient: "customer@example.invalid",
  idempotencyKey: "booking:booking-1:CONFIRMED"
};

test("valid message goes through notificationService.create with its idempotency key", async () => {
  const calls = [];
  await withCreate(async (input) => { calls.push(input); return { ...input, status: "SENT" }; }, async () => {
    const result = await handleNotificationMessage(JSON.stringify(valid), "t[0]@1");
    assert.equal(result, "handled");
  });
  assert.equal(calls.length, 1);
  assert.equal(calls[0].idempotencyKey, "booking:booking-1:CONFIRMED");
  assert.equal(calls[0].recipient, "customer@example.invalid");
  assert.ok(calls[0].id, "a new id is generated");
});

test("invalid JSON is skipped, not retried", async () => {
  let called = false;
  await withCreate(async () => { called = true; }, async () => {
    assert.equal(await handleNotificationMessage("{not json", "t[0]@2"), "skipped");
  });
  assert.equal(called, false);
});

test("message failing validation is skipped, not retried", async () => {
  let called = false;
  await withCreate(async () => { called = true; }, async () => {
    const bad = { ...valid, channel: "PIGEON" };
    assert.equal(await handleNotificationMessage(JSON.stringify(bad), "t[0]@3"), "skipped");
  });
  assert.equal(called, false);
});

test("database errors propagate so Kafka redelivers the message", async () => {
  await withCreate(async () => { throw new Error("connection refused"); }, async () => {
    await assert.rejects(
      handleNotificationMessage(JSON.stringify(valid), "t[0]@4"),
      /connection refused/
    );
  });
});
