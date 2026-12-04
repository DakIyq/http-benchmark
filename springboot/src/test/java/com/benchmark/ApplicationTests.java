package com.benchmark;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpRequest.BodyPublishers;
import java.net.http.HttpResponse;
import java.net.http.HttpResponse.BodyHandlers;

import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.boot.test.context.SpringBootTest;

/** Starts the real server on a random port and exercises it over HTTP. */
@SpringBootTest(webEnvironment = SpringBootTest.WebEnvironment.RANDOM_PORT)
class ApplicationTests {

    @Value("${local.server.port}")
    int port;

    private final HttpClient client = HttpClient.newHttpClient();

    private HttpResponse<String> get(String path) throws Exception {
        return client.send(HttpRequest.newBuilder(uri(path)).GET().build(), BodyHandlers.ofString());
    }

    private HttpResponse<String> post(String body, boolean withContentType) throws Exception {
        HttpRequest.Builder b = HttpRequest.newBuilder(uri("/items")).POST(BodyPublishers.ofString(body));
        if (withContentType) {
            b.header("Content-Type", "application/json");
        }
        return client.send(b.build(), BodyHandlers.ofString());
    }

    private URI uri(String path) {
        return URI.create("http://localhost:" + port + path);
    }

    @Test
    void getAndPost() throws Exception {
        // POST a valid item
        var res = post("{\"name\":\"apple\",\"price\":1.5}", true);
        assertEquals(201, res.statusCode(), res.body());
        assertTrue(res.body().contains("\"id\":1"), res.body());
        assertTrue(res.body().contains("\"name\":\"apple\""), res.body());

        // POST an invalid item (missing name)
        assertEquals(400, post("{\"price\":2}", true).statusCode());

        // POST malformed JSON
        assertEquals(400, post("{not json", true).statusCode());

        // POST without a Content-Type header is still accepted
        res = post("{\"name\":\"pear\",\"price\":2}", false);
        assertEquals(201, res.statusCode(), res.body());
        assertTrue(res.body().contains("\"id\":2"), res.body());

        // GET the item back
        res = get("/items/1");
        assertEquals(200, res.statusCode());
        assertTrue(res.body().contains("\"name\":\"apple\""), res.body());

        // GET a missing item / invalid id
        assertEquals(404, get("/items/99").statusCode());
        assertEquals(400, get("/items/abc").statusCode());

        // GET ping
        res = get("/ping");
        assertEquals(200, res.statusCode());
        assertEquals("{\"message\":\"pong\"}", res.body());
    }
}
