// The physical-line lexer inserts these two markers. See the specification.
Document = Trivia* Header? Node* !.
Trivia = Comment? LF
Node = INDENT (Line Node*)? DEDENT / Line
Line = (Comment / Marker / Packed / Table / KeyLine / Value &LF / RawText)? LF
Header = "$schema" ":"? Space+ (!"\t" LineChar)+ LF
Comment = "#" RawText?
Marker = "-" (Space+ (Packed / KeyLine / Value / RawText))? &LF
Packed = Assignment (Space+ Assignment)* &LF
KeyLine = Key (":" &LF / Colon LineValue / Space+ LineValue)? &LF
LineValue = (Packed / Table / PositionalPrefix / Value) &LF / RawText
Table = Cell (Space Space+ Cell)+ &LF
Cell = Quoted / (!(Space Space / LF / "\t") LineChar)+
PositionalPrefix = Value (Space+ Value)+ &LF
Assignment = AssignmentKey "=" Value
AssignmentKey = Quoted / (!(WhiteSpace / "\uFEFF" / Equals / ColonBoundary / Bracket / '"') LineChar)+
Key = Quoted / (!(Space / LF / Equals / ColonBoundary / Bracket / '"' / "\t") LineChar)+

Value = Quoted / Container / Bare
Container = List / Map / Arguments
List = "[" Space* (&OwnComma ListEntry (Separator ListEntry)+ / !OwnComma (SpaceValue (Space+ SpaceValue)*)?) Space* "]"
ListEntry = CommaValue Space* &(CommaBoundary / "]")
Map = "{" Space* (&OwnComma MapEntry (Separator MapEntry)+ / !OwnComma (MapPair (Space+ MapPair)*)?) Space* "}"
MapEntry = ExplicitKey Space* Colon CommaValue Space* &(CommaBoundary / "}")
MapPair = ExplicitKey Space* Colon SpaceValue
Arguments = "(" Space* (&OwnComma CommaArguments / !OwnComma SpaceArguments?) Space* ")"
CommaArguments = CommaNamed (Separator CommaNamed)*
               / CommaPosition (Separator CommaPosition)* (Separator CommaNamed)*
CommaPosition = CommaValue Space* &(CommaBoundary / ")")
CommaNamed = ExplicitKey "=" CommaPosition
SpaceArguments = Named (Space+ Named)*
               / SpacePosition (Space+ SpacePosition)* (Space+ Named)*
SpacePosition = !Named SpaceValue
Named = ExplicitKey "=" SpaceValue

SpaceValue = Quoted / Container / Bare
CommaValue = Quoted / Container / Bare (Space+ Bare)*
ExplicitKey = Quoted / Bare
Bare = (!(Space / Equals / ColonBoundary / CommaBoundary / TrailingPunctuation / Reserved) LineChar)+
OwnComma = (Quoted / Container / !(Bracket / '"' / CommaBoundary / LF) LineChar)* CommaBoundary
TrailingPunctuation = [,:] &("]" / "}" / ")")
Separator = Space* "," Space+
CommaBoundary = "," &(Space / LF)
ColonBoundary = ":" &(Space / LF)
Colon = ":" Space+
Equals = "="
Reserved = Bracket / '"' / WhiteSpace / [\u0000-\u001f\u007f]
Bracket = "[" / "]" / "{" / "}" / "(" / ")"
Quoted = '"' (Escape / [^"\\\u0000-\u001f\u007f])* '"'
Escape = "\\" (["\\/bfnrt] / "u" (HighSurrogate "\\u" LowSurrogate / !SurrogatePrefix Hex Hex Hex Hex))
HighSurrogate = [dD] [89aAbB] Hex Hex
LowSurrogate = [dD] [c-fC-F] Hex Hex
SurrogatePrefix = [dD] [89a-fA-F]
Hex = [0-9a-fA-F]

RawText = LineChar+
LineChar = ![\u0000-\u0008\u000A-\u001F\u007F\uE000\uE001] .
WhiteSpace = [\u0009-\u000D\u0020\u0085\u00A0\u1680\u2000-\u200A\u2028-\u2029\u202F\u205F\u3000]
Space = " "
LF = "\n"
INDENT = "\uE000"
DEDENT = "\uE001"
