package main

import (
	"log"
	"net/http"
	"os"
	"strconv"
	"sync"
	"sync/atomic"

	"github.com/gin-gonic/gin"
)

// Item is the resource handled by the API.
type Item struct {
	ID    int64   `json:"id"`
	Name  string  `json:"name" binding:"required"`
	Price float64 `json:"price" binding:"gte=0"`
}

// store is a thread-safe in-memory store. IDs come from an atomic counter so
// the write lock is held only for the map insert.
type store struct {
	mu     sync.RWMutex
	items  map[int64]Item
	nextID atomic.Int64
}

func newStore() *store {
	return &store{items: make(map[int64]Item, 1024)}
}

func (s *store) get(id int64) (Item, bool) {
	s.mu.RLock()
	it, ok := s.items[id]
	s.mu.RUnlock()
	return it, ok
}

func (s *store) create(it Item) Item {
	it.ID = s.nextID.Add(1)
	s.mu.Lock()
	s.items[it.ID] = it
	s.mu.Unlock()
	return it
}

func setupRouter(s *store) *gin.Engine {
	// gin.New() instead of gin.Default(): skips the Logger middleware, which
	// writes a line to stdout for every request and dominates benchmark cost.
	r := gin.New()
	r.Use(gin.Recovery())

	// GET /ping - minimal health check / baseline GET.
	r.GET("/ping", func(c *gin.Context) {
		c.JSON(http.StatusOK, gin.H{"message": "pong"})
	})

	// GET /items/:id - fetch one item.
	r.GET("/items/:id", func(c *gin.Context) {
		id, err := strconv.ParseInt(c.Param("id"), 10, 64)
		if err != nil {
			c.JSON(http.StatusBadRequest, gin.H{"error": "invalid id"})
			return
		}
		it, ok := s.get(id)
		if !ok {
			c.JSON(http.StatusNotFound, gin.H{"error": "item not found"})
			return
		}
		c.JSON(http.StatusOK, it)
	})

	// POST /items - create an item from a JSON body.
	r.POST("/items", func(c *gin.Context) {
		var in Item
		if err := c.ShouldBindJSON(&in); err != nil {
			c.JSON(http.StatusBadRequest, gin.H{"error": err.Error()})
			return
		}
		c.JSON(http.StatusCreated, s.create(in))
	})

	return r
}

func main() {
	if os.Getenv("GIN_MODE") == "" {
		gin.SetMode(gin.ReleaseMode)
	}

	port := os.Getenv("PORT")
	if port == "" {
		port = "8080"
	}

	r := setupRouter(newStore())
	log.Printf("listening on :%s", port)
	if err := r.Run(":" + port); err != nil {
		log.Fatal(err)
	}
}
