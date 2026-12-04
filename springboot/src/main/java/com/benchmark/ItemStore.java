package com.benchmark;

import java.util.HashMap;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.atomic.AtomicLong;
import java.util.concurrent.locks.ReentrantReadWriteLock;

import org.springframework.stereotype.Component;

/**
 * Thread-safe in-memory store, deliberately the same design as the Go and
 * Rust versions: a map guarded by a read/write lock, with IDs from an atomic
 * counter so the write lock covers only the insert.
 */
@Component
public class ItemStore {

    private final Map<Long, Item> items = new HashMap<>(1024);
    private final ReentrantReadWriteLock lock = new ReentrantReadWriteLock();
    private final AtomicLong nextId = new AtomicLong();

    public Optional<Item> get(long id) {
        lock.readLock().lock();
        try {
            return Optional.ofNullable(items.get(id));
        } finally {
            lock.readLock().unlock();
        }
    }

    public Item create(String name, double price) {
        Item item = new Item(nextId.incrementAndGet(), name, price);
        lock.writeLock().lock();
        try {
            items.put(item.id(), item);
        } finally {
            lock.writeLock().unlock();
        }
        return item;
    }

    public record Item(long id, String name, double price) {}
}
