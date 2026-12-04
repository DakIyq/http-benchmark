package main

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/gin-gonic/gin"
)

func init() { gin.SetMode(gin.TestMode) }

func TestGetAndPost(t *testing.T) {
	r := setupRouter(newStore())

	// POST a valid item
	w := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodPost, "/items", strings.NewReader(`{"name":"apple","price":1.5}`))
	req.Header.Set("Content-Type", "application/json")
	r.ServeHTTP(w, req)
	if w.Code != http.StatusCreated {
		t.Fatalf("POST status = %d, body = %s", w.Code, w.Body)
	}
	var created Item
	if err := json.Unmarshal(w.Body.Bytes(), &created); err != nil || created.ID != 1 || created.Name != "apple" {
		t.Fatalf("unexpected created item: %+v (err %v)", created, err)
	}

	// POST an invalid item (missing name)
	w = httptest.NewRecorder()
	req = httptest.NewRequest(http.MethodPost, "/items", strings.NewReader(`{"price":2}`))
	req.Header.Set("Content-Type", "application/json")
	r.ServeHTTP(w, req)
	if w.Code != http.StatusBadRequest {
		t.Fatalf("invalid POST status = %d", w.Code)
	}

	// GET the item back
	w = httptest.NewRecorder()
	r.ServeHTTP(w, httptest.NewRequest(http.MethodGet, "/items/1", nil))
	if w.Code != http.StatusOK {
		t.Fatalf("GET status = %d", w.Code)
	}

	// GET a missing item
	w = httptest.NewRecorder()
	r.ServeHTTP(w, httptest.NewRequest(http.MethodGet, "/items/99", nil))
	if w.Code != http.StatusNotFound {
		t.Fatalf("GET missing status = %d", w.Code)
	}

	// GET ping
	w = httptest.NewRecorder()
	r.ServeHTTP(w, httptest.NewRequest(http.MethodGet, "/ping", nil))
	if w.Code != http.StatusOK || !strings.Contains(w.Body.String(), "pong") {
		t.Fatalf("ping = %d %s", w.Code, w.Body)
	}
}

func BenchmarkPing(b *testing.B) {
	r := setupRouter(newStore())
	req := httptest.NewRequest(http.MethodGet, "/ping", nil)
	b.ReportAllocs()
	for b.Loop() {
		r.ServeHTTP(httptest.NewRecorder(), req)
	}
}

func BenchmarkGetItem(b *testing.B) {
	s := newStore()
	s.create(Item{Name: "apple", Price: 1.5})
	r := setupRouter(s)
	req := httptest.NewRequest(http.MethodGet, "/items/1", nil)
	b.ReportAllocs()
	for b.Loop() {
		r.ServeHTTP(httptest.NewRecorder(), req)
	}
}

func BenchmarkPostItem(b *testing.B) {
	r := setupRouter(newStore())
	body := []byte(`{"name":"apple","price":1.5}`)
	b.ReportAllocs()
	for b.Loop() {
		req := httptest.NewRequest(http.MethodPost, "/items", bytes.NewReader(body))
		req.Header.Set("Content-Type", "application/json")
		r.ServeHTTP(httptest.NewRecorder(), req)
	}
}

func BenchmarkParallelGetPost(b *testing.B) {
	s := newStore()
	s.create(Item{Name: "apple", Price: 1.5})
	r := setupRouter(s)
	body := []byte(`{"name":"apple","price":1.5}`)
	b.ReportAllocs()
	b.RunParallel(func(pb *testing.PB) {
		i := 0
		for pb.Next() {
			var req *http.Request
			if i%2 == 0 {
				req = httptest.NewRequest(http.MethodGet, "/items/1", nil)
			} else {
				req = httptest.NewRequest(http.MethodPost, "/items", bytes.NewReader(body))
				req.Header.Set("Content-Type", "application/json")
			}
			r.ServeHTTP(httptest.NewRecorder(), req)
			i++
		}
	})
}
