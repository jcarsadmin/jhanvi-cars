// Shared by POST /notifications and the Kafka consumer, so both accept exactly the same input.
import { z } from "zod";

export const channelSchema =
  z.enum(["EMAIL", "SMS", "PUSH"]);

export const statusSchema =
  z.enum([
    "PENDING",
    "SENT",
    "FAILED",
    "READ"
  ]);

export const createNotificationSchema = z.object({
  userId: z.string().min(1),
  bookingId: z.string().min(1).nullable().optional(),
  channel: channelSchema,
  title: z.string().min(1).max(200),
  message: z.string().min(1).max(5000),
  status: statusSchema.default("PENDING"),
  recipient: z.string().min(1).max(320),
  idempotencyKey: z.string().min(1).max(200).optional()
});
