import { randomUUID } from "crypto";
import { Consumer, EachMessagePayload, Kafka, logLevel } from "kafkajs";
import { createNotificationSchema } from "../validation/notificationSchemas";
import { notificationService } from "../services/notificationService";

/**
 * Consumes notification requests that auth-service and booking-service publish to Kafka
 * (NOTIFICATIONS_TRANSPORT=kafka) and runs them through the same path as POST /notifications.
 *
 *   KAFKA_BROKERS               comma-separated bootstrap servers
 *   KAFKA_NOTIFICATIONS_TOPIC   default "notification-requests"
 *   KAFKA_CONSUMER_GROUP        default "notification-service"
 *
 * Delivery is at-least-once: an offset is committed only after the message is handled.
 * A redelivered message is harmless because notificationService.create() returns the
 * existing row for a known idempotencyKey instead of sending again.
 *
 * Malformed messages (bad JSON, failed validation) are logged and skipped, so one bad
 * message can't block the partition. Anything else (e.g. the database is down) is thrown,
 * and kafkajs retries it with backoff without committing the offset.
 */
export type HandleResult = "handled" | "skipped";

/** Handles one message. Throws only for errors worth retrying (the offset isn't committed). */
export async function handleNotificationMessage(raw: string, where: string): Promise<HandleResult> {
  let body: unknown;
  try {
    body = JSON.parse(raw);
  } catch {
    console.error(`Skipping ${where}: not valid JSON`);
    return "skipped";
  }

  const parsed = createNotificationSchema.safeParse(body);
  if (!parsed.success) {
    console.error(`Skipping ${where}: validation failed`, JSON.stringify(parsed.error.flatten()));
    return "skipped";
  }

  const notification = await notificationService.create({
    id: randomUUID(),
    ...parsed.data
  });

  console.log(`Handled ${where}: notification ${notification.id} (${notification.status})`);
  return "handled";
}

export async function startNotificationConsumer(): Promise<Consumer> {
  const brokers = (process.env.KAFKA_BROKERS ?? "")
    .split(",")
    .map((b) => b.trim())
    .filter(Boolean);

  if (brokers.length === 0) {
    throw new Error("KAFKA_BROKERS is not set");
  }

  const topic = process.env.KAFKA_NOTIFICATIONS_TOPIC ?? "notification-requests";

  const kafka = new Kafka({
    clientId: "notification-service",
    brokers,
    logLevel: logLevel.WARN,
    retry: { initialRetryTime: 500, retries: 10 }
  });

  const consumer = kafka.consumer({
    groupId: process.env.KAFKA_CONSUMER_GROUP ?? "notification-service"
  });

  await consumer.connect();
  await consumer.subscribe({ topic, fromBeginning: false });

  await consumer.run({
    eachMessage: async ({ message, partition }: EachMessagePayload) => {
      await handleNotificationMessage(
        message.value?.toString() ?? "",
        `${topic}[${partition}]@${message.offset}`
      );
    }
  });

  console.log(`Consuming notification requests from ${topic}`);
  return consumer;
}
