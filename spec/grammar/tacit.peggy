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

Value = Quoted / List / Map / Bare
List = "[" Space* (&OwnComma CommaList / !OwnComma SpaceList?) Space* "]"
CommaList = ListEntry (Separator ListEntry)+
SpaceList = ListValue (Space+ ListValue)*
ListEntry = (Quoted / List / Map / MultiwordList) Space* &(CommaBoundary / "]")
ListValue = (Quoted / List / Map / ListBare) !(Space* ":" &"]")
Map = "{" Space* (&OwnComma (CommaMap / CommaImplicitMap) / !OwnComma (SpaceMap / ImplicitMap)?) Space* "}"
CommaMap = MapEntry (Separator MapEntry)+
CommaImplicitMap = ImplicitEntry (Separator ImplicitEntry)+
SpaceMap = Pair (Space+ Pair)*
ImplicitMap = ImplicitPair (Space+ ImplicitPair)*
MapEntry = ExplicitKey ("=" !Space / Space* Colon) MapValue
ImplicitEntry = ImplicitKey Space+ MapValue
MapValue = (Quoted / List / Map / MultiwordMap) Space* &(CommaBoundary / "}")
Pair = ExplicitKey ("=" !Space / Space* Colon) (Quoted / List / Map / Bare)
ImplicitPair = ImplicitKey Space+ (Quoted / List / Map / Bare)
ExplicitKey = Quoted / (!(Space / Equals / ColonBoundary / CommaBoundary / TrailingPunctuation) BareChar)+
ImplicitKey = ExplicitKey

MultiwordList = ListBare (Space+ ListBare)*
MultiwordMap = Bare (Space+ Bare)*
ListBare = Bare !(Space* ":" &"]")
Bare = (!(Space / Equals / ColonBoundary / CommaBoundary / TrailingPunctuation) BareChar)+
BareChar = !(Bracket / WhiteSpace / '"' / [\u0000-\u001f\u007f]) LineChar
TrailingPunctuation = [,:] &("]" / "}")
// Scan only this level. Quoted and nested spans consume their own commas.
OwnComma = (Quoted / List / Map / !(Bracket / '"' / CommaBoundary) LineChar)* CommaBoundary
Separator = Space* "," &Space Space+
CommaBoundary = "," &(Space / LF)
ColonBoundary = ":" &(Space / LF)
Colon = ":" Space+
Equals = "="
Bracket = "[" / "]" / "{" / "}"

Quoted = '"' (Escape / [^"\\\u0000-\u001f])* '"'
Escape = "\\" (["\\/bfnrt] / "u" Hex Hex Hex Hex)
Hex = [0-9a-fA-F]
RawText = LineChar+
LineChar = ![\n\uE000\uE001] .
WhiteSpace = [\u0009-\u000D\u0020\u0085\u00A0\u1680\u2000-\u200A\u2028-\u2029\u202F\u205F\u3000]
Space = " "
LF = "\n"
INDENT = "\uE000"
DEDENT = "\uE001"
