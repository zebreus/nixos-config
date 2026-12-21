//! Stalwart's MTA hook at the DATA stage: its request, the mail that goes to
//! Gmail, and the answer that Stalwart gives the client.

use std::fmt;

use mail_parser::MessageParser;
use serde::{Deserialize, Serialize};

#[derive(Deserialize)]
pub struct Request {
    pub envelope: Envelope,
    pub message: Message,
}

#[derive(Deserialize)]
pub struct Envelope {
    /// In lower case.
    pub to: Vec<Address>,
}

#[derive(Deserialize)]
pub struct Address {
    pub address: String,
}

#[derive(Deserialize)]
pub struct Message {
    /// Each field's name and its value as it was sent, from after the colon to
    /// the end of its last line.
    pub headers: Vec<(String, String)>,
    /// The body after the empty line.
    pub contents: String,
}

/// Why a mail wasn't sent: temporary errors make the client try again later.
pub enum Error {
    Temporary(String),
    Permanent(String),
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter) -> fmt::Result {
        let (Error::Temporary(message) | Error::Permanent(message)) = self;
        f.write_str(message)
    }
}

/// The mail for Gmail, which sends it to the addresses in its To, Cc and Bcc
/// fields instead of to an envelope: the client's mail without its Bcc, and a
/// Bcc with the envelope's other recipients.
pub fn mail(request: &Request) -> Result<Vec<u8>, String> {
    let Message { headers, contents } = &request.message;
    // Stalwart's request only has text: bytes that aren't UTF-8 are lost.
    if headers
        .iter()
        .flat_map(|(name, value)| [name, value])
        .chain([contents])
        .any(|text| text.contains(char::REPLACEMENT_CHARACTER))
    {
        return Err("The mail has text that isn't UTF-8".into());
    }
    let fields: String = headers
        .iter()
        .filter(|(name, _)| !name.eq_ignore_ascii_case("bcc"))
        .map(|(name, value)| format!("{name}:{value}"))
        .collect();

    let parsed = MessageParser::default()
        .parse_headers(&fields)
        .ok_or("The mail's header can't be parsed")?;
    let mut visible = Vec::new();
    for list in parsed.all_to().chain(parsed.all_cc()) {
        for address in list.mailboxes().filter_map(|mailbox| mailbox.address()) {
            let address = address.to_lowercase();
            if !request.envelope.to.iter().any(|to| to.address == address) {
                return Err(format!(
                    "{address} is in To or Cc, but isn't a recipient: Gmail would send to it"
                ));
            }
            visible.push(address);
        }
    }
    let hidden: Vec<&str> = request
        .envelope
        .to
        .iter()
        .map(|to| to.address.as_str())
        .filter(|address| !visible.iter().any(|visible| visible == address))
        .collect();

    let bcc = if hidden.is_empty() {
        String::new()
    } else {
        format!("Bcc: {}\r\n", hidden.join(", "))
    };
    Ok(format!("{bcc}{fields}\r\n{contents}").into_bytes())
}

#[derive(Serialize)]
pub struct Response {
    action: &'static str,
    response: Reply,
}

#[derive(Serialize)]
struct Reply {
    status: u16,
    enhanced_status: &'static str,
    message: String,
}

impl Response {
    /// Stalwart answers 250 and drops the mail, which Gmail sent.
    pub fn sent(id: &str) -> Self {
        Self::new(
            "discard",
            250,
            "2.0.0",
            format!("Sent through Gmail as {id}"),
        )
    }

    pub fn failed(error: Error) -> Self {
        match error {
            Error::Temporary(message) => Self::new("reject", 451, "4.3.0", message),
            Error::Permanent(message) => Self::new("reject", 554, "5.3.0", message),
        }
    }

    fn new(
        action: &'static str,
        status: u16,
        enhanced_status: &'static str,
        message: String,
    ) -> Self {
        // Stalwart sends it as one line.
        let message = message.replace(['\r', '\n'], " ");
        Self {
            action,
            response: Reply {
                status,
                enhanced_status,
                message,
            },
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn request(to: &[&str], headers: &[(&str, &str)], contents: &str) -> Request {
        Request {
            envelope: Envelope {
                to: to
                    .iter()
                    .map(|address| Address {
                        address: address.to_string(),
                    })
                    .collect(),
            },
            message: Message {
                headers: headers
                    .iter()
                    .map(|(name, value)| (name.to_string(), value.to_string()))
                    .collect(),
                contents: contents.into(),
            },
        }
    }

    fn mail_text(request: &Request) -> String {
        String::from_utf8(mail(request).unwrap()).unwrap()
    }

    #[test]
    fn keeps_the_mail() {
        let request = request(
            &["b@example.org", "c@example.org"],
            &[
                ("From", " a@example.com\r\n"),
                ("to", " B <B@example.org>,\r\n\tc@example.org\r\n"),
                ("Subject", " Hi\r\n"),
            ],
            "Hello\r\n",
        );
        assert_eq!(
            mail_text(&request),
            "From: a@example.com\r\nto: B <B@example.org>,\r\n\tc@example.org\r\nSubject: Hi\r\n\r\nHello\r\n"
        );
    }

    #[test]
    fn puts_the_other_recipients_in_bcc() {
        let request = request(
            &["b@example.org", "c@example.org", "d@example.org"],
            &[
                ("From", " a@example.com\r\n"),
                ("To", " b@example.org\r\n"),
                ("Cc", " Group: c@example.org;\r\n"),
                ("Bcc", " x@example.org\r\n"),
            ],
            "",
        );
        assert_eq!(
            mail_text(&request),
            "Bcc: d@example.org\r\nFrom: a@example.com\r\nTo: b@example.org\r\nCc: Group: c@example.org;\r\n\r\n"
        );
    }

    #[test]
    fn rejects_shown_addresses_that_arent_recipients() {
        let request = request(
            &["b@example.org"],
            &[("To", " b@example.org, c@example.org\r\n")],
            "",
        );
        assert!(mail(&request).unwrap_err().contains("c@example.org"));
    }

    #[test]
    fn rejects_lost_bytes() {
        let request = request(
            &["b@example.org"],
            &[("To", " b@example.org\r\n")],
            "\u{FFFD}",
        );
        assert!(mail(&request).is_err());
    }
}
