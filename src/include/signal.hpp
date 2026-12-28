#pragma once

#include <csignal>

#include "duckdb/common/error_data.hpp"
#include "duckdb/common/shared_ptr.hpp"
#include "duckdb/main/client_context.hpp"

// As in rapi.hpp, which this header does not include
[[noreturn]] void rapi_error_with_context(const std::string &context, const std::string &message);
[[noreturn]] void rapi_error_with_context(const std::string &context, const std::exception &e);
[[noreturn]] void rapi_error_with_context(const std::string &context, const duckdb::ErrorData &error_data);

// Toy repo: https://github.com/krlmlr/cancel.test

namespace duckdb {

//! ScopedInterruptHandler serves a dual purpose:
//! 1. Install interrupt handler: Installs a signal handler to catch SIGINT
//!    and properly interrupt DuckDB operations by calling ClientContext::Interrupt()
//! 2. Avoid reentrant calls: Ensures only one ScopedInterruptHandler is active at a time,
//!    preventing deadlocks when operations are called from within signal handlers
//!    (such as progress bar callbacks). Throws "ScopedInterruptHandler already active"
//!    if instantiated while another instance is already active.
//! Both end with the engine call, not with the scope: Disable() gives up the handler and the slot,
//! and the owner of an instance disables it before it signals an R condition, with Error() or HandleInterrupt().
//! R signals a condition before it unwinds, with the owner's frame still on the stack,
//! and the R code that runs there, a calling handler or a finalizer, may query DuckDB again (duckdb/duckdb-r#3093).
//! Only the owner knows that its engine call is over. Code the engine calls back, the glue's or an extension's,
//! reports its errors underneath a query that still runs and holds its lock, and leaves the instance alone.
class ScopedInterruptHandler {
private:
	shared_ptr<ClientContext> context;

	// Written by the signal handler and read by HandleInterrupt() outside it,
	// which is the one round trip the standard only guarantees for a
	// volatile sig_atomic_t: a plain bool leaves the compiler free to keep
	// the read in a register across the call the handler interrupts.
	volatile sig_atomic_t interrupted = 0;

	// oldhandler stores the old signal handler
	// so that it can be restored when the object is destroyed.
	// An instance constructed without a context installs nothing, so the
	// initializer is what keeps the unused slot from holding a stale handler.
	typedef void (*sig_t)(int);
	sig_t oldhandler = SIG_DFL;

	static ScopedInterruptHandler *instance;

private:
	ScopedInterruptHandler() = delete;
	ScopedInterruptHandler(const ScopedInterruptHandler &) = delete;
	ScopedInterruptHandler &operator=(const ScopedInterruptHandler &) = delete;
	ScopedInterruptHandler(ScopedInterruptHandler &&) = delete;

public:
	ScopedInterruptHandler(shared_ptr<ClientContext> context_);
	~ScopedInterruptHandler();

	//! Raises the R interrupt if the call was interrupted, after Disable().
	//! Returns otherwise, with the instance as it was.
	void HandleInterrupt();
	//! Ends the instance ahead of its scope: restores the previous SIGINT handler and releases the slot.
	//! For the owner, once its engine call has returned. Idempotent, and the destructor does the same.
	void Disable();
	//! Signals an R error for the owner, as rapi_error_with_context() does, after Disable().
	//! A C++ exception needs none of this: the destructor runs before it becomes an R error.
	template <class T>
	[[noreturn]] void Error(const std::string &error_context, const T &error) {
		Disable();
		::rapi_error_with_context(error_context, error);
	}

	//! Whether an instance is installed: a query is running, on this connection or another one.
	static bool IsActive();
	//! Whether the installed instance belongs to `context`, whose query then holds its lock.
	static bool IsActiveFor(const ClientContext &context);

private:
	static void signal_handler(int signum);
};

} // namespace duckdb
