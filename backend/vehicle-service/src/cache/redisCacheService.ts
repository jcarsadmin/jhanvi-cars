import Redis from "ioredis";

/**
 * Read-through cache for vehicle lookups, backed by Redis.
 *
 * Same contract as the old Memcached cache: every call is best-effort.
 * If Redis is down, get() returns null and set()/delete() just log, so
 * requests fall through to Postgres instead of failing.
 *
 * Config:
 *   REDIS_URL          redis://redis:6379 (in-cluster Service in the Helm chart)
 *   REDIS_TTL_SECONDS  default 60
 *   REDIS_KEY_PREFIX   default "vehicle:" (keeps keys apart if Redis is shared)
 */
export class RedisCacheService {
  private client: Redis;
  private ttlSeconds: number;
  private prefix: string;

  constructor() {
    const url = process.env.REDIS_URL || "redis://localhost:6379";

    this.ttlSeconds = Number(process.env.REDIS_TTL_SECONDS || "60");
    this.prefix = process.env.REDIS_KEY_PREFIX ?? "vehicle:";

    this.client = new Redis(url, {
      // Fail fast instead of queueing commands while Redis is unreachable,
      // so a cache outage never slows requests down.
      enableOfflineQueue: false,
      maxRetriesPerRequest: 1,
      connectTimeout: 2000,
      retryStrategy: (times) => Math.min(times * 500, 5000)
    });

    this.client.on("error", (error) => {
      console.error("Redis connection error:", error.message);
    });
  }

  private key(key: string): string {
    return `${this.prefix}${key}`;
  }

  async get<T>(key: string): Promise<T | null> {
    try {
      const value = await this.client.get(this.key(key));
      return value ? (JSON.parse(value) as T) : null;
    } catch (error) {
      console.error(`Redis GET failed for key ${key}:`, error);
      return null;
    }
  }

  async set<T>(key: string, value: T, ttlSeconds = this.ttlSeconds): Promise<void> {
    try {
      await this.client.set(this.key(key), JSON.stringify(value), "EX", ttlSeconds);
    } catch (error) {
      console.error(`Redis SET failed for key ${key}:`, error);
    }
  }

  async delete(key: string): Promise<void> {
    try {
      await this.client.del(this.key(key));
    } catch (error) {
      console.error(`Redis DELETE failed for key ${key}:`, error);
    }
  }

  async quit(): Promise<void> {
    await this.client.quit().catch(() => undefined);
  }
}
