require("dotenv").config({ path: "./Config/config.env" });

const express = require("express");
const cors = require("cors");
const bodyParser = require("body-parser");
const { connectdb } = require("./Config/db");
const morgan = require("morgan");
const mongoose = require("mongoose");

const AuthRouter = require("./routes/auth");
const NotesRouter = require("./routes/notes");
const folderRouter = require("./routes/folder");
const profileRouter = require("./routes/profile");
const fileRouter = require("./routes/file");

const app = express();

/* middleware */
app.use(cors());
app.use(bodyParser.json({ limit: "30mb" }));
app.use(morgan("dev"));

/* connect database */
connectdb();

/* health checks */
// Liveness: process is up. Intentionally does not check the DB.
app.get("/healthz", (req, res) => {
    res.status(200).send("ok");
});

// Readiness: only ready to serve traffic when MongoDB is connected.
app.get("/readyz", (req, res) => {
    const ready = mongoose.connection.readyState === 1;
    res.status(ready ? 200 : 503).send(ready ? "ready" : "db not connected");
});

/* test route */
app.get("/", (req, res) => {
    res.send("Hello");
});

/* routes */
app.use("/auth", AuthRouter);
app.use("/notes", NotesRouter);
app.use("/folder", folderRouter);
app.use("/profile", profileRouter);
app.use("/file", fileRouter);

/* server */
app.listen(process.env.PORT, () => {
    console.log(`Server running on port ${process.env.PORT}`);
});