//
//  Schema.swift
//  LUMORA
//
//  Versioned SQLite schema. Migrations are append-only: never edit a shipped
//  migration, add a new one and bump `latestVersion`.
//

import Foundation

enum Schema {
    static let latestVersion = 1

    static let migrations: [String] = [
        // v1 — initial schema
        """
        CREATE TABLE IF NOT EXISTS scan_sessions (
            id TEXT PRIMARY KEY,
            kind TEXT NOT NULL,
            started_at REAL NOT NULL,
            finished_at REAL,
            status TEXT NOT NULL,
            items_found INTEGER NOT NULL DEFAULT 0,
            bytes_found INTEGER NOT NULL DEFAULT 0,
            items_cleaned INTEGER NOT NULL DEFAULT 0,
            bytes_cleaned INTEGER NOT NULL DEFAULT 0,
            note TEXT
        );
        CREATE INDEX IF NOT EXISTS idx_scan_sessions_started ON scan_sessions(started_at DESC);

        CREATE TABLE IF NOT EXISTS scan_results (
            id TEXT PRIMARY KEY,
            session_id TEXT NOT NULL REFERENCES scan_sessions(id) ON DELETE CASCADE,
            category TEXT NOT NULL,
            title TEXT NOT NULL,
            detail TEXT,
            path TEXT,
            size_bytes INTEGER NOT NULL DEFAULT 0,
            risk TEXT,
            actionable INTEGER NOT NULL DEFAULT 0,
            metadata_json TEXT
        );
        CREATE INDEX IF NOT EXISTS idx_scan_results_session ON scan_results(session_id);
        CREATE INDEX IF NOT EXISTS idx_scan_results_category ON scan_results(category);

        CREATE TABLE IF NOT EXISTS cleanup_operations (
            id TEXT PRIMARY KEY,
            session_id TEXT REFERENCES scan_sessions(id) ON DELETE SET NULL,
            started_at REAL NOT NULL,
            finished_at REAL,
            mode TEXT NOT NULL,
            items_removed INTEGER NOT NULL DEFAULT 0,
            bytes_freed INTEGER NOT NULL DEFAULT 0,
            status TEXT NOT NULL,
            details_json TEXT
        );
        CREATE INDEX IF NOT EXISTS idx_cleanup_started ON cleanup_operations(started_at DESC);

        CREATE TABLE IF NOT EXISTS file_records (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            path TEXT NOT NULL UNIQUE,
            size_bytes INTEGER NOT NULL DEFAULT 0,
            modified_at REAL,
            hash TEXT,
            kind TEXT,
            last_seen REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_file_records_hash ON file_records(hash);
        CREATE INDEX IF NOT EXISTS idx_file_records_size ON file_records(size_bytes DESC);

        CREATE TABLE IF NOT EXISTS applications (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            bundle_id TEXT,
            path TEXT NOT NULL UNIQUE,
            name TEXT NOT NULL,
            developer TEXT,
            version TEXT,
            size_bytes INTEGER NOT NULL DEFAULT 0,
            modified_at REAL,
            last_seen REAL NOT NULL
        );
        CREATE UNIQUE INDEX IF NOT EXISTS idx_applications_bundle ON applications(bundle_id, path);
        CREATE INDEX IF NOT EXISTS idx_applications_name ON applications(name);

        CREATE TABLE IF NOT EXISTS startup_items (
            id TEXT PRIMARY KEY,
            label TEXT NOT NULL,
            path TEXT NOT NULL,
            type TEXT NOT NULL,
            enabled INTEGER NOT NULL DEFAULT 1,
            owner TEXT,
            last_seen REAL NOT NULL
        );

        CREATE TABLE IF NOT EXISTS browser_profiles (
            id TEXT PRIMARY KEY,
            browser TEXT NOT NULL,
            profile_name TEXT NOT NULL,
            path TEXT NOT NULL,
            last_seen REAL NOT NULL
        );

        CREATE TABLE IF NOT EXISTS duplicate_groups (
            id TEXT PRIMARY KEY,
            session_id TEXT REFERENCES scan_sessions(id) ON DELETE CASCADE,
            hash TEXT NOT NULL,
            size_bytes INTEGER NOT NULL,
            file_count INTEGER NOT NULL,
            keep_path TEXT,
            created_at REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_duplicate_groups_session ON duplicate_groups(session_id);

        CREATE TABLE IF NOT EXISTS photo_analyses (
            id TEXT PRIMARY KEY,
            path TEXT NOT NULL UNIQUE,
            size_bytes INTEGER NOT NULL,
            modified_at REAL,
            content_hash TEXT,
            perceptual_hash TEXT,
            blur_score REAL,
            luminance REAL,
            contrast REAL,
            width INTEGER,
            height INTEGER,
            analyzed_at REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_photo_hash ON photo_analyses(content_hash);

        CREATE TABLE IF NOT EXISTS automation_schedules (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            kind TEXT NOT NULL,
            cadence TEXT NOT NULL,
            hour INTEGER NOT NULL DEFAULT 3,
            minute INTEGER NOT NULL DEFAULT 0,
            weekday INTEGER,
            day_of_month INTEGER,
            interval_minutes INTEGER,
            enabled INTEGER NOT NULL DEFAULT 1,
            destructive INTEGER NOT NULL DEFAULT 0,
            config_json TEXT,
            last_run REAL,
            next_run REAL,
            created_at REAL NOT NULL
        );

        CREATE TABLE IF NOT EXISTS cloud_connections (
            id TEXT PRIMARY KEY,
            provider TEXT NOT NULL,
            display_name TEXT NOT NULL,
            account TEXT,
            keychain_ref TEXT NOT NULL,
            scopes TEXT,
            created_at REAL NOT NULL,
            last_sync REAL
        );

        CREATE TABLE IF NOT EXISTS activity_log (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            date REAL NOT NULL,
            category TEXT NOT NULL,
            message TEXT NOT NULL,
            details TEXT
        );
        CREATE INDEX IF NOT EXISTS idx_activity_date ON activity_log(date DESC);

        CREATE TABLE IF NOT EXISTS exclusion_rules (
            id TEXT PRIMARY KEY,
            path TEXT NOT NULL UNIQUE,
            created_at REAL NOT NULL
        );

        CREATE TABLE IF NOT EXISTS update_history (
            id TEXT PRIMARY KEY,
            app_path TEXT NOT NULL,
            app_name TEXT NOT NULL,
            from_version TEXT,
            to_version TEXT,
            source TEXT,
            action TEXT NOT NULL,
            date REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_update_history_date ON update_history(date DESC);

        CREATE TABLE IF NOT EXISTS bookmark_snapshots (
            id TEXT PRIMARY KEY,
            browser TEXT NOT NULL,
            source_path TEXT NOT NULL,
            backup_path TEXT NOT NULL,
            item_count INTEGER NOT NULL DEFAULT 0,
            created_at REAL NOT NULL
        );
        """
    ]
}
