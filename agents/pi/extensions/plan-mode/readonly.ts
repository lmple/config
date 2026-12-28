// Splits a shell line into its simple commands, for utils.ts's allowlist to
// check each one: pi's own check only looked at how the line starts, so
// `ls; anything` ran in plan mode. Also refuses the options that make an
// allowlisted command write a file or run another. What it can't read for
// sure (substitutions, here-documents) it refuses. A guard rail, not a sandbox.

// Each simple command of LINE as its words, quotes removed, or undefined
// when it holds something this doesn't follow
export function simpleCommands(line: string): string[][] | undefined {
	const commands: string[][] = [];
	let words: string[] = [];
	let word: string | undefined;
	let brace = false;
	let ok = true;
	const endWord = () => {
		if (word === undefined) return;
		// {-delete,x} expands to an option the checks below wouldn't see
		if (brace && (word.startsWith("-") || /[{,]-/.test(word))) ok = false;
		words.push(word);
		word = undefined;
		brace = false;
	};
	const endCommand = () => {
		endWord();
		if (words.length > 0) commands.push(words);
		words = [];
	};

	for (let i = 0; i < line.length; i++) {
		const c = line[i];
		const next = line[i + 1];
		if (c === "'") {
			const end = line.indexOf("'", i + 1);
			if (end < 0) return undefined;
			word = (word ?? "") + line.slice(i + 1, end);
			i = end;
		} else if (c === '"') {
			word ??= "";
			for (i++; line[i] !== '"'; i++) {
				if (i >= line.length || line[i] === "`" || (line[i] === "$" && line[i + 1] === "(")) return undefined;
				if (line[i] === "\\" && '"\\$`\n'.includes(line[i + 1] ?? "x")) i++;
				word += line[i];
			}
		} else if (c === "\\") {
			if (next === undefined) return undefined;
			if (next !== "\n") word = (word ?? "") + next;
			i++;
		} else if (c === "`" || (c === "$" && "('\"".includes(next ?? "x")) || ("<>".includes(c) && next === "(") || (c === "<" && next === "<")) {
			return undefined;
		} else if (c === "#" && word === undefined) {
			while (i + 1 < line.length && line[i + 1] !== "\n") i++;
		} else if (";|&()\n".includes(c)) {
			endCommand();
		} else if (/\s/.test(c)) {
			endWord();
		} else {
			if (c === "{") brace = true;
			word = (word ?? "") + c;
		}
	}
	endCommand();
	return ok ? commands : undefined;
}

const some = (args: string[], pattern: RegExp): boolean => args.some((a) => pattern.test(a));
const every = (args: string[], pattern: RegExp): boolean => args.every((a) => pattern.test(a));
const isOption = (arg: string): boolean => arg.startsWith("-") && arg !== "-";

// curl's options that take a value and only change how it reads
const CURL_VALUE = /^(-[HAemw]|--(header|user-agent|referer|max-time|connect-timeout|retry|write-out|url))$/;
const CURL_FLAG =
	/^(-[fsSLIiv46kgG]+|--(fail|silent|show-error|location|head|include|verbose|compressed|get|globoff|http1\.1|http2)|--(header|user-agent|referer|max-time|connect-timeout|retry|write-out|url)=.*)$/;

function curlReads(args: string[]): boolean {
	const options = args.filter((a, i) => isOption(a) && !CURL_VALUE.test(args[i - 1] ?? ""));
	return options.every((a) => CURL_VALUE.test(a) || CURL_FLAG.test(a));
}

// sed -n scripts that only print: addresses with p, q, d or =, or an s///
// without the w and e flags
const SED_ADDRESS = String.raw`(?:\d+|\$|/(?:[^/\\]|\\.)*/)`;
const SED_COMMAND = String.raw`(?:${SED_ADDRESS}(?:\s*,\s*(?:\+?\d+|${SED_ADDRESS}))?\s*!?\s*)?(?:[pqd=]|s/(?:[^/\\]|\\.)*/(?:[^/\\]|\\.)*/[gpI0-9]*)`;
const SED_SCRIPT = new RegExp(String.raw`^\s*${SED_COMMAND}(?:\s*;\s*${SED_COMMAND})*\s*;?\s*$`);

function sedReads(args: string[]): boolean {
	if (!args.filter(isOption).every((a) => /^-[nEr]*e?$/.test(a))) return false;
	const after = args.filter((_, i) => /^-[nEr]*e$/.test(args[i - 1] ?? ""));
	const scripts = after.length > 0 ? after : args.filter((a) => !isOption(a)).slice(0, 1);
	return scripts.length > 0 && every(scripts, SED_SCRIPT);
}

// git branch and git remote list, or change the repository, by their arguments
const BRANCH_LIST = /^(-l|--(list|contains|no-contains|merged|no-merged|points-at|sort|format)(=.*)?)$/;

function gitReads([subcommand, ...args]: string[]): boolean {
	if (some(args, /^--ou/)) return false; // --output, which git lets you shorten
	if (subcommand === "branch") {
		const options = args.filter(isOption);
		const lists = some(options, BRANCH_LIST);
		return (
			options.every((a) => BRANCH_LIST.test(a) || /^(-[arv]+|--(all|remotes|verbose|show-current|no-color|no-column))$/.test(a)) &&
			(lists || options.length === args.length)
		);
	}
	if (subcommand === "remote") {
		// -v can come before any of its commands, those that change it too
		const [action] = args.filter((a) => !/^(-v|--verbose)$/.test(a));
		return action === undefined || action === "show" || action === "get-url";
	}
	return true;
}

// Whether COMMAND, one the allowlist lets through, only reads with these
// arguments
export function argumentsOnlyRead([command, ...args]: string[]): boolean {
	switch (command) {
		case "find":
			return !some(args, /^-(delete|exec|execdir|ok|okdir|fls|fprint0?|fprintf)$/);
		case "fd":
			return !some(args, /^(-[a-zA-Z]*[xX]|--exec)/);
		case "rg":
			return !some(args, /^--(pre|hostname-bin)(=|$)/);
		case "sort":
			return !some(args, /^(-[a-zA-Z]*[oT]|--(o|c.*prog))/);
		case "tree":
			return !some(args, /^(-[a-zA-Z]*o$|--output)/);
		case "uniq": // its second file is written
			return args.filter((a) => !isOption(a)).length <= 1;
		case "env": // anything after it is a command to run
			return args.length === 0;
		case "awk":
			return !some(args, /\bsystem\s*\(|\||^\s*@|^-[fiEl]|^--(file|include|exec|load)/);
		case "sed":
			return sedReads(args);
		case "curl":
			return curlReads(args);
		case "wget":
			return every(args.filter((a, i) => isOption(a) && !(a === "-O" && args[i + 1] === "-")), /^(-q|--quiet)$/);
		case "file":
			return !some(args, /^(-[a-zA-Z]*C|--compile)/);
		case "bat":
			return !some(args, /^--pager/);
		case "less":
		case "more":
			return !some(args, /^(\+|-[a-zA-Z]*[oOkK]|--(log|lesskey))/);
		case "npm":
			return !args.includes("fix");
		case "git":
			return gitReads(args);
		default:
			return true;
	}
}
