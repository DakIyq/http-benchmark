use std::{
    collections::HashMap,
    env,
    sync::{
        Arc, RwLock,
        atomic::{AtomicI64, Ordering},
    },
};

use axum::{
    Json, Router,
    body::Bytes,
    extract::{Path, State},
    http::StatusCode,
    response::{IntoResponse, Response},
    routing::{get, post},
};
use serde::{Deserialize, Serialize};

/// Item is the resource handled by the API.
#[derive(Clone, Serialize, Deserialize, Debug, PartialEq)]
struct Item {
    id: i64,
    name: String,
    price: f64,
}

/// Request body for POST /items.
#[derive(Deserialize)]
struct NewItem {
    #[serde(default)]
    name: String,
    #[serde(default)]
    price: f64,
}

#[derive(Serialize)]
struct Message {
    message: &'static str,
}

#[derive(Serialize)]
struct ErrorBody {
    error: String,
}

/// Thread-safe in-memory store. IDs come from an atomic counter so the write
/// lock is held only for the map insert. A std RwLock is used because the
/// critical sections are tiny and never cross an `.await`.
struct Store {
    items: RwLock<HashMap<i64, Item>>,
    next_id: AtomicI64,
}

impl Store {
    fn new() -> Self {
        Self {
            items: RwLock::new(HashMap::with_capacity(1024)),
            next_id: AtomicI64::new(0),
        }
    }

    fn get(&self, id: i64) -> Option<Item> {
        self.items.read().unwrap().get(&id).cloned()
    }

    fn create(&self, name: String, price: f64) -> Item {
        let id = self.next_id.fetch_add(1, Ordering::Relaxed) + 1;
        let item = Item { id, name, price };
        self.items.write().unwrap().insert(id, item.clone());
        item
    }
}

type AppState = Arc<Store>;

fn error(code: StatusCode, msg: impl Into<String>) -> Response {
    (code, Json(ErrorBody { error: msg.into() })).into_response()
}

/// GET /ping - minimal health check / baseline GET.
async fn ping() -> Json<Message> {
    Json(Message { message: "pong" })
}

/// GET /items/:id - fetch one item.
async fn get_item(State(store): State<AppState>, Path(id): Path<String>) -> Response {
    let Ok(id) = id.parse::<i64>() else {
        return error(StatusCode::BAD_REQUEST, "invalid id");
    };
    match store.get(id) {
        Some(item) => Json(item).into_response(),
        None => error(StatusCode::NOT_FOUND, "item not found"),
    }
}

/// POST /items - create an item from a JSON body.
/// The raw body is parsed directly (instead of the `Json` extractor) so the
/// request is accepted regardless of Content-Type, matching Gin's
/// `ShouldBindJSON` behaviour.
async fn create_item(State(store): State<AppState>, body: Bytes) -> Response {
    let input: NewItem = match serde_json::from_slice(&body) {
        Ok(v) => v,
        Err(e) => return error(StatusCode::BAD_REQUEST, e.to_string()),
    };
    if input.name.is_empty() {
        return error(StatusCode::BAD_REQUEST, "name is required");
    }
    if !(input.price >= 0.0) {
        return error(StatusCode::BAD_REQUEST, "price must be >= 0");
    }
    (StatusCode::CREATED, Json(store.create(input.name, input.price))).into_response()
}

fn app(store: AppState) -> Router {
    Router::new()
        .route("/ping", get(ping))
        .route("/items/{id}", get(get_item))
        .route("/items", post(create_item))
        .with_state(store)
}

#[tokio::main]
async fn main() {
    let port = env::var("PORT").unwrap_or_else(|_| "8080".to_string());
    let listener = tokio::net::TcpListener::bind(format!("0.0.0.0:{port}"))
        .await
        .expect("failed to bind port");
    println!("listening on :{port}");
    axum::serve(listener, app(Arc::new(Store::new())))
        .await
        .expect("server error");
}

#[cfg(test)]
mod tests {
    use super::*;
    use axum::body::Body;
    use axum::http::Request;
    use http_body_util::BodyExt;
    use tower::ServiceExt;

    async fn send(app: &Router, req: Request<Body>) -> (StatusCode, Vec<u8>) {
        let res = app.clone().oneshot(req).await.unwrap();
        let status = res.status();
        let body = res.into_body().collect().await.unwrap().to_bytes().to_vec();
        (status, body)
    }

    fn get_req(uri: &str) -> Request<Body> {
        Request::get(uri).body(Body::empty()).unwrap()
    }

    fn post_req(json: &'static str) -> Request<Body> {
        Request::post("/items")
            .header("content-type", "application/json")
            .body(Body::from(json))
            .unwrap()
    }

    #[tokio::test]
    async fn get_and_post() {
        let app = app(Arc::new(Store::new()));

        // POST a valid item
        let (status, body) = send(&app, post_req(r#"{"name":"apple","price":1.5}"#)).await;
        assert_eq!(status, StatusCode::CREATED);
        let created: Item = serde_json::from_slice(&body).unwrap();
        assert_eq!(created, Item { id: 1, name: "apple".into(), price: 1.5 });

        // POST an invalid item (missing name)
        let (status, _) = send(&app, post_req(r#"{"price":2}"#)).await;
        assert_eq!(status, StatusCode::BAD_REQUEST);

        // POST malformed JSON
        let (status, _) = send(&app, post_req("{not json")).await;
        assert_eq!(status, StatusCode::BAD_REQUEST);

        // POST without a Content-Type header is still accepted
        let req = Request::post("/items")
            .body(Body::from(r#"{"name":"pear","price":2}"#))
            .unwrap();
        let (status, body) = send(&app, req).await;
        assert_eq!(status, StatusCode::CREATED);
        assert_eq!(serde_json::from_slice::<Item>(&body).unwrap().id, 2);

        // GET the item back
        let (status, body) = send(&app, get_req("/items/1")).await;
        assert_eq!(status, StatusCode::OK);
        assert_eq!(serde_json::from_slice::<Item>(&body).unwrap(), created);

        // GET a missing item / invalid id
        assert_eq!(send(&app, get_req("/items/99")).await.0, StatusCode::NOT_FOUND);
        assert_eq!(send(&app, get_req("/items/abc")).await.0, StatusCode::BAD_REQUEST);

        // GET ping
        let (status, body) = send(&app, get_req("/ping")).await;
        assert_eq!(status, StatusCode::OK);
        assert_eq!(body, br#"{"message":"pong"}"#);
    }
}
