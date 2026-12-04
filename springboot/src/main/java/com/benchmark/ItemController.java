package com.benchmark;

import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RestController;

import tools.jackson.core.JacksonException;
import tools.jackson.databind.json.JsonMapper;

@RestController
public class ItemController {

    record Message(String message) {}

    record ErrorBody(String error) {}

    /** POST body. Boxed price so a missing field reads as null -> 0, like Go/Rust. */
    record NewItem(String name, Double price) {}

    private static final Message PONG = new Message("pong");

    private final ItemStore store;
    private final JsonMapper json;

    public ItemController(ItemStore store, JsonMapper json) {
        this.store = store;
        this.json = json;
    }

    private static ResponseEntity<Object> error(HttpStatus status, String msg) {
        return ResponseEntity.status(status).body(new ErrorBody(msg));
    }

    /** GET /ping - minimal health check / baseline GET. */
    @GetMapping("/ping")
    public Message ping() {
        return PONG;
    }

    /** GET /items/{id} - fetch one item. */
    @GetMapping("/items/{id}")
    public ResponseEntity<Object> getItem(@PathVariable String id) {
        long parsed;
        try {
            parsed = Long.parseLong(id);
        } catch (NumberFormatException e) {
            return error(HttpStatus.BAD_REQUEST, "invalid id");
        }
        return store.get(parsed)
                .<ResponseEntity<Object>>map(ResponseEntity::ok)
                .orElseGet(() -> error(HttpStatus.NOT_FOUND, "item not found"));
    }

    /**
     * POST /items - create an item from a JSON body.
     * The body is taken as raw bytes and parsed here, instead of binding
     * {@code @RequestBody NewItem}, so any Content-Type (or none) is accepted,
     * matching Gin's ShouldBindJSON and the Axum version.
     */
    @PostMapping("/items")
    public ResponseEntity<Object> createItem(@RequestBody(required = false) byte[] body) {
        if (body == null || body.length == 0) {
            return error(HttpStatus.BAD_REQUEST, "request body is empty");
        }
        NewItem in;
        try {
            in = json.readValue(body, NewItem.class);
        } catch (JacksonException e) {
            return error(HttpStatus.BAD_REQUEST, e.getOriginalMessage());
        }
        if (in == null || in.name() == null || in.name().isEmpty()) {
            return error(HttpStatus.BAD_REQUEST, "name is required");
        }
        double price = in.price() == null ? 0 : in.price();
        if (!(price >= 0)) {
            return error(HttpStatus.BAD_REQUEST, "price must be >= 0");
        }
        return ResponseEntity.status(HttpStatus.CREATED).body(store.create(in.name(), price));
    }
}
